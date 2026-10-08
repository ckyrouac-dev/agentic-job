#!/bin/bash

# Never trace commands: callers may have inherited secrets in the environment.
set +x
set -euo pipefail

usage() {
   cat >&2 <<'EOF'
Usage: ai-sandbox.sh SANDBOX_NAME [--herdr-primary-workspace-id ID]
       [--herdr-primary-worktree-path PATH] [--herdr-worktree ID REPORTED_PATH MOUNT_PATH SOURCE_REPO_ROOT ...]
       [--herdr-owner-marker MARKER_PATH SESSION_ID]
       [WORKTREE_PATH ...]

Create and configure a detached Podman container. It does not start an agent
or require a terminal or AGENT_VAULT_TOKEN. Worktrees are mounted read-write at
their absolute paths; linked worktrees also mount only their exact common Git
directory. Session libvirt runs QEMU with the invoking host user's privileges.
EOF
}

if (($# < 1)); then
   usage
   exit 2
fi

SANDBOX_NAME=$1
shift

if [[ ! $SANDBOX_NAME =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
   echo "Invalid sandbox name: use letters, numbers, '.', '_' or '-' (starting with a letter or number)." >&2
   exit 2
fi

SUPPLIED_WORKTREE_PATHS=()
HERDR_WORKSPACE_IDS=()
HERDR_WORKTREE_PATHS=()
HERDR_MOUNT_PATH_INPUTS=()
HERDR_SOURCE_REPO_ROOTS=()
HERDR_OWNER_MARKER_PATHS=()
HERDR_SESSION_IDS=()
HERDR_MOUNT_PATHS=()
PRIMARY_WORKSPACE_ID=
PRIMARY_WORKTREE_PATH=
HERDR_METADATA_SEEN=false
while (($# > 0)); do
   case "$1" in
      --herdr-primary-workspace-id)
         (($# >= 2)) || { echo 'Missing value for --herdr-primary-workspace-id' >&2; exit 2; }
         [[ -z $PRIMARY_WORKSPACE_ID ]] || { echo 'Duplicate --herdr-primary-workspace-id' >&2; exit 2; }
         PRIMARY_WORKSPACE_ID=$2
         HERDR_METADATA_SEEN=true
         shift 2
         ;;
      --herdr-primary-worktree-path)
         (($# >= 2)) || { echo 'Missing value for --herdr-primary-worktree-path' >&2; exit 2; }
         [[ -z $PRIMARY_WORKTREE_PATH ]] || { echo 'Duplicate --herdr-primary-worktree-path' >&2; exit 2; }
         PRIMARY_WORKTREE_PATH=$2
         HERDR_METADATA_SEEN=true
         shift 2
         ;;
      --herdr-worktree)
         (($# >= 5)) || { echo 'Usage: --herdr-worktree WORKSPACE_ID REPORTED_PATH MOUNT_PATH SOURCE_REPO_ROOT' >&2; exit 2; }
         HERDR_WORKSPACE_IDS+=("$2")
         HERDR_WORKTREE_PATHS+=("$3")
         HERDR_MOUNT_PATH_INPUTS+=("$4")
         HERDR_SOURCE_REPO_ROOTS+=("$5")
         HERDR_OWNER_MARKER_PATHS+=("")
         HERDR_SESSION_IDS+=("")
         HERDR_METADATA_SEEN=true
         shift 5
         ;;
      --herdr-owner-marker)
          (($# >= 3)) || { echo 'Usage: --herdr-owner-marker MARKER_PATH SESSION_ID' >&2; exit 2; }
          ((${#HERDR_WORKSPACE_IDS[@]} > 0)) || { echo '--herdr-owner-marker must follow --herdr-worktree' >&2; exit 2; }
          marker_index=$((${#HERDR_WORKSPACE_IDS[@]} - 1))
          [[ -z ${HERDR_OWNER_MARKER_PATHS[$marker_index]} && -z ${HERDR_SESSION_IDS[$marker_index]} ]] || \
             { echo 'Duplicate --herdr-owner-marker' >&2; exit 2; }
          HERDR_OWNER_MARKER_PATHS[marker_index]=$2
          HERDR_SESSION_IDS[marker_index]=$3
          HERDR_METADATA_SEEN=true
          shift 3
          ;;
      *)
         SUPPLIED_WORKTREE_PATHS+=("$1")
         shift
         ;;
   esac
done

if [[ $HERDR_METADATA_SEEN == true ]]; then
   if [[ -z $PRIMARY_WORKSPACE_ID || -z $PRIMARY_WORKTREE_PATH || ${#HERDR_WORKSPACE_IDS[@]} -eq 0 ]]; then
      echo 'Incomplete Herdr ownership metadata; primary ID, primary path, and associated worktrees are required.' >&2
      exit 2
   fi
   primary_associations=0
   for i in "${!HERDR_WORKSPACE_IDS[@]}"; do
      workspace_id=${HERDR_WORKSPACE_IDS[$i]}
      worktree_path=${HERDR_WORKTREE_PATHS[$i]}
      mount_path=${HERDR_MOUNT_PATH_INPUTS[$i]}
      source_repo_root=${HERDR_SOURCE_REPO_ROOTS[$i]}
      if [[ -z $workspace_id || -z $worktree_path || -z $mount_path || -z $source_repo_root || $workspace_id == *[[:cntrl:]]* || $worktree_path == *[[:cntrl:]]* || $mount_path == *[[:cntrl:]]* || $source_repo_root == *[[:cntrl:]]* ]]; then
         echo 'Herdr ownership metadata contains an empty value or control character.' >&2
         exit 2
      fi
      if [[ $source_repo_root != /* ]] || ! canonical_source_root=$(realpath -e -- "$source_repo_root") || \
         [[ ! -d $canonical_source_root || $canonical_source_root != "$source_repo_root" ]]; then
         echo 'Herdr source repository root must be an existing canonical directory.' >&2
         exit 2
      fi
      marker_path=${HERDR_OWNER_MARKER_PATHS[$i]}
      session_id=${HERDR_SESSION_IDS[$i]}
      if [[ -z $marker_path || -z $session_id || $marker_path != /* || \
         $marker_path == *[[:cntrl:]]* || ! $session_id =~ ^[a-f0-9]{32}$ ]]; then
         echo 'Each Herdr worktree requires a valid owner marker path and session ID.' >&2
         exit 2
      fi
      if [[ $workspace_id == "$PRIMARY_WORKSPACE_ID" && $worktree_path == "$PRIMARY_WORKTREE_PATH" ]]; then
         ((primary_associations += 1))
      fi
      for ((j = 0; j < i; j++)); do
         if [[ ${HERDR_WORKSPACE_IDS[$j]} == "$workspace_id" ]]; then
            echo "Duplicate Herdr workspace ID in ownership metadata: $workspace_id" >&2
            exit 2
         fi
      done
   done
   if ((primary_associations != 1)); then
      echo 'Herdr ownership metadata must include the exact primary workspace and path once.' >&2
      exit 2
   fi
fi

WORKTREE_ROOT_INPUT=${AI_SANDBOX_WORKTREE_ROOT:-"$HOME/projects"}
WORKTREE_ROOTS=()
COMMON_GITDIR_ROOTS=()
if ((${#SUPPLIED_WORKTREE_PATHS[@]} > 0)); then
   if [[ -n ${AI_SANDBOX_WORKTREE_ROOT:-} ]]; then
      if ! WORKTREE_ROOT=$(realpath -e -- "$WORKTREE_ROOT_INPUT") || [[ ! -d $WORKTREE_ROOT ]]; then
         echo "Worktree root does not exist or is not a directory: $WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      if [[ $WORKTREE_ROOT == / ]]; then
         echo "Worktree root must not be /: $WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      WORKTREE_ROOTS+=("$WORKTREE_ROOT")
      COMMON_GITDIR_ROOTS+=("$WORKTREE_ROOT")
   elif [[ -d $WORKTREE_ROOT_INPUT ]]; then
      if ! WORKTREE_ROOT=$(realpath -e -- "$WORKTREE_ROOT_INPUT") || [[ ! -d $WORKTREE_ROOT ]]; then
         echo "Cannot resolve worktree root: $WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      if [[ $WORKTREE_ROOT == / ]]; then
         echo "Worktree root must not be /: $WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      WORKTREE_ROOTS+=("$WORKTREE_ROOT")
      COMMON_GITDIR_ROOTS+=("$WORKTREE_ROOT")
   fi

   HERDR_WORKTREE_ROOT_INPUT="$HOME/.herdr/worktrees"
   if [[ -d $HERDR_WORKTREE_ROOT_INPUT ]]; then
      if ! HERDR_WORKTREE_ROOT=$(realpath -e -- "$HERDR_WORKTREE_ROOT_INPUT") || [[ ! -d $HERDR_WORKTREE_ROOT ]]; then
         echo "Cannot resolve Herdr worktree root: $HERDR_WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      if [[ $HERDR_WORKTREE_ROOT == / ]]; then
         echo "Herdr worktree root must not be /: $HERDR_WORKTREE_ROOT_INPUT" >&2
         exit 2
      fi
      WORKTREE_ROOTS+=("$HERDR_WORKTREE_ROOT")
   fi

   if [[ -d $HOME/projects ]]; then
      if ! PROJECTS_ROOT=$(realpath -e -- "$HOME/projects") || [[ ! -d $PROJECTS_ROOT ]]; then
         echo "Cannot resolve projects directory: $HOME/projects" >&2
         exit 2
      fi
      if [[ $PROJECTS_ROOT == / ]]; then
         echo "Projects root must not be /: $HOME/projects" >&2
         exit 2
      fi
      COMMON_GITDIR_ROOTS+=("$PROJECTS_ROOT")
   fi

   if ((${#WORKTREE_ROOTS[@]} == 0)); then
      echo "No allowed worktree roots exist (expected $WORKTREE_ROOT_INPUT or $HERDR_WORKTREE_ROOT_INPUT)." >&2
      exit 2
   fi
fi

path_is_within_roots() {
   local path=$1 root
   shift
   for root in "$@"; do
      if [[ $root == / ]]; then
         [[ $path == /* ]] && return 0
      elif [[ $path == "$root" || $path == "$root/"* ]]; then
         return 0
      fi
   done
   return 1
}

path_is_within_worktree_root() {
   path_is_within_roots "$1" "${WORKTREE_ROOTS[@]}"
}

path_is_within_gitdir_root() {
   path_is_within_roots "$1" "${COMMON_GITDIR_ROOTS[@]}"
}

if [[ ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then
   echo "Cannot start sandbox: /dev/fuse is unavailable or not accessible to this user; rootless nested Podman requires it." >&2
   exit 1
fi

if [[ -z ${XDG_RUNTIME_DIR:-} ]]; then
   echo "Cannot find the host user-session libvirt socket: XDG_RUNTIME_DIR is not set. Start user-session libvirt and retry." >&2
   exit 1
fi

if ! HOST_RUNTIME_DIR=$(realpath -e -- "$XDG_RUNTIME_DIR") || [[ ! -d $HOST_RUNTIME_DIR ]]; then
   echo "Cannot resolve XDG_RUNTIME_DIR to a directory: $XDG_RUNTIME_DIR" >&2
   exit 1
fi
LIBVIRT_DIR="$HOST_RUNTIME_DIR/libvirt"
if ! canonical_libvirt_dir=$(realpath -e -- "$LIBVIRT_DIR") || \
   [[ ! -d $canonical_libvirt_dir || $canonical_libvirt_dir != "$LIBVIRT_DIR" ]]; then
   echo "Cannot use the user-session libvirt directory: $LIBVIRT_DIR (it must be a real directory, not a symlink)." >&2
   exit 1
fi

HOST_UID=$(id -u)
LIBVIRT_SOCKET=
for socket_name in virtqemud-sock libvirt-sock; do
   socket_candidate="$LIBVIRT_DIR/$socket_name"
   if [[ -S $socket_candidate && ! -L $socket_candidate ]]; then
      if ! socket_uid=$(stat -c '%u' -- "$socket_candidate") || [[ $socket_uid != "$HOST_UID" ]]; then
         continue
      fi
      if ! canonical_socket=$(realpath -e -- "$socket_candidate") || \
         [[ $canonical_socket != "$LIBVIRT_DIR/$socket_name" ]]; then
         continue
      fi
      LIBVIRT_SOCKET=$canonical_socket
      break
   fi
done

if [[ -z $LIBVIRT_SOCKET ]]; then
   echo "Cannot find a host user-session libvirt socket under $XDG_RUNTIME_DIR/libvirt (expected virtqemud-sock or libvirt-sock). Start your user-session libvirt daemon/socket and retry; this launcher does not use system libvirt." >&2
   exit 1
fi
if [[ $LIBVIRT_SOCKET == *,* ]]; then
   echo "The host libvirt socket path contains a comma and cannot be mounted safely by Podman: $LIBVIRT_SOCKET" >&2
   exit 1
fi
if [[ $LIBVIRT_SOCKET == *'"'* ]]; then
   echo "The host libvirt socket path contains a double quote and cannot be mounted safely by Podman: $LIBVIRT_SOCKET" >&2
   exit 1
fi

FULL_SANDBOX_NAME="ai-sandbox-$SANDBOX_NAME"
LIBVIRT_CONTAINER_SOCKET=/sandbox/.local/run/libvirt/session.sock

WORKTREE_PATHS=()
COMMON_GITDIRS=()
MOUNTED_PATHS=()

path_is_mounted() {
   local candidate
   for candidate in "${MOUNTED_PATHS[@]}"; do
      [[ $candidate == "$1" ]] && return 0
   done
   return 1
}

for supplied_path in "${SUPPLIED_WORKTREE_PATHS[@]}"; do
   if [[ $supplied_path == *'"'* ]]; then
      echo "Worktree paths containing double quotes cannot be passed safely through Podman's mount syntax: $supplied_path" >&2
      exit 2
   fi
   if ! worktree=$(realpath -e -- "$supplied_path") || [[ ! -d $worktree ]]; then
      echo "Invalid worktree path: $supplied_path" >&2
      exit 2
   fi
   if ! path_is_within_worktree_root "$worktree"; then
      echo "Worktree path is outside the configured projects and Herdr worktree roots: $worktree" >&2
      exit 2
   fi
   if [[ $worktree == *,* ]]; then
      echo "Worktree paths containing commas cannot be passed to Podman's bind-mount syntax: $worktree" >&2
      exit 2
   fi
   if [[ $worktree == *'"'* ]]; then
      echo "Worktree paths containing double quotes cannot be passed safely through Podman's mount syntax: $worktree" >&2
      exit 2
   fi
   if path_is_mounted "$worktree"; then
      continue
   fi
   if ! top_level=$(git -C "$worktree" rev-parse --show-toplevel 2>/dev/null) || \
      [[ $(realpath -e -- "$top_level") != "$worktree" ]]; then
      echo "Not a Git worktree root: $worktree" >&2
      exit 2
   fi

   WORKTREE_PATHS+=("$worktree")
   MOUNTED_PATHS+=("$worktree")

   if ! common_gitdir=$(git -C "$worktree" rev-parse --git-common-dir 2>/dev/null); then
      echo "Cannot determine the common Git directory for: $worktree" >&2
      exit 2
   fi
   if [[ $common_gitdir != /* ]]; then
      common_gitdir="$worktree/$common_gitdir"
   fi
   if ! common_gitdir=$(realpath -e -- "$common_gitdir") || [[ ! -d $common_gitdir ]]; then
      echo "Cannot resolve the common Git directory for: $worktree" >&2
      exit 2
   fi
   if [[ $common_gitdir == *'"'* ]]; then
      echo "The common Git directory contains a double quote and cannot be mounted safely: $common_gitdir" >&2
      exit 2
   fi
   if ! path_is_within_gitdir_root "$common_gitdir"; then
      echo "The common Git directory is outside the allowed projects/worktree roots: $common_gitdir" >&2
      exit 2
   fi

   # Ordinary repositories keep their common Git directory inside the selected
   # worktree, so that directory is already included in its bind mount. Linked
   # worktrees keep it elsewhere; mount only that exact directory, not its
   # repository or home-directory parent.
   case "$common_gitdir/" in
      "$worktree/"*) ;;
      *)
         if [[ $common_gitdir == *,* ]]; then
            echo "The common Git directory contains a comma and cannot be mounted safely: $common_gitdir" >&2
            exit 2
         fi
         if ! path_is_mounted "$common_gitdir"; then
            COMMON_GITDIRS+=("$common_gitdir")
            MOUNTED_PATHS+=("$common_gitdir")
         fi
         ;;
   esac
done

if [[ $HERDR_METADATA_SEEN == true ]]; then
   for i in "${!HERDR_WORKTREE_PATHS[@]}"; do
      metadata_path=${HERDR_WORKTREE_PATHS[$i]}
      mount_path=${HERDR_MOUNT_PATH_INPUTS[$i]}
      exact_worktree_mount=false
      for worktree in "${WORKTREE_PATHS[@]}"; do
         [[ $mount_path == "$worktree" ]] && exact_worktree_mount=true
      done
      if [[ $metadata_path != /* || $mount_path != /* ]] || ! canonical_metadata_path=$(realpath -e -- "$metadata_path") || \
         [[ $canonical_metadata_path != "$mount_path" || $exact_worktree_mount != true ]]; then
         echo "Herdr ownership path does not resolve to an exact mounted worktree path: $metadata_path" >&2
         exit 2
      fi
      marker_path=${HERDR_OWNER_MARKER_PATHS[$i]}
      session_id=${HERDR_SESSION_IDS[$i]}
      if [[ -n $marker_path ]]; then
         if ! worktree_gitdir=$(git -C "$mount_path" rev-parse --absolute-git-dir 2>/dev/null) || \
            ! worktree_gitdir=$(realpath -e -- "$worktree_gitdir") || [[ ! -d $worktree_gitdir ]]; then
            echo "Cannot resolve the Git administrative directory for Herdr worktree: $metadata_path" >&2
            exit 2
         fi
         expected_marker="$worktree_gitdir/.herdr-sessionizer-owner"
         if [[ $marker_path != "$expected_marker" || -L $marker_path || ! -f $marker_path ]] || \
             ! marker_size=$(stat -c '%s' -- "$marker_path") || \
             [[ ! $marker_size =~ ^[0-9]+$ || $marker_size != 33 ]] || \
             ! IFS= read -r marker_contents < "$marker_path" || [[ $marker_contents != "$session_id" ]]; then
            echo "Herdr owner marker does not match the exact worktree Git administrative directory: $metadata_path" >&2
            exit 2
         fi
      fi
      HERDR_MOUNT_PATHS+=("$mount_path")
   done
fi

AGENT_VAULT_ADDR=http://host.containers.internal:14321
PODMAN_ARGS=(
   run -d
   --name "$FULL_SANDBOX_NAME"
   --user sandbox
   "--userns=keep-id:uid=1000,gid=1000"
   --tmpfs /tmp
   --workdir /sandbox
   --device /dev/fuse
   --env AGENT_VAULT_ADDR="$AGENT_VAULT_ADDR"
   --env AGENT_VAULT_VAULT=default
   --env OPENAI_API_KEY=dummy
   --env ATLASSIAN_MCP_TOKEN=dummy
   --env XDG_RUNTIME_DIR=/tmp/runtime-sandbox
   --env "LIBVIRT_DEFAULT_URI=qemu+unix:///session?socket=$LIBVIRT_CONTAINER_SOCKET"
   # This read-only socket still grants the full qemu:///session API
   # privileges; the user explicitly chose this session-libvirt mode.
   --mount "type=bind,src=$LIBVIRT_SOCKET,dst=$LIBVIRT_CONTAINER_SOCKET,ro=true"
  )

if [[ $HERDR_METADATA_SEEN == true ]]; then
   PODMAN_ARGS+=(
      --label 'io.herdr-sessionizer.owner=herdr-sessionizer'
      --label "io.herdr-sessionizer.branch=$SANDBOX_NAME"
      --label "io.herdr-sessionizer.primary-workspace-id=$PRIMARY_WORKSPACE_ID"
      --label "io.herdr-sessionizer.primary-worktree-path=$PRIMARY_WORKTREE_PATH"
      --label "io.herdr-sessionizer.worktree-count=${#HERDR_WORKSPACE_IDS[@]}"
   )
   for i in "${!HERDR_WORKSPACE_IDS[@]}"; do
      PODMAN_ARGS+=(
         --label "io.herdr-sessionizer.worktree.$i.workspace-id=${HERDR_WORKSPACE_IDS[$i]}"
         --label "io.herdr-sessionizer.worktree.$i.path=${HERDR_WORKTREE_PATHS[$i]}"
         --label "io.herdr-sessionizer.worktree.$i.mount-path=${HERDR_MOUNT_PATHS[$i]}"
         --label "io.herdr-sessionizer.worktree.$i.source-repo-root=${HERDR_SOURCE_REPO_ROOTS[$i]}"
      )
       PODMAN_ARGS+=(
          --label "io.herdr-sessionizer.worktree.$i.owner-marker-path=${HERDR_OWNER_MARKER_PATHS[$i]}"
          --label "io.herdr-sessionizer.worktree.$i.session-id=${HERDR_SESSION_IDS[$i]}"
       )
   done
fi

for worktree in "${WORKTREE_PATHS[@]}"; do
   PODMAN_ARGS+=(--mount "type=bind,src=$worktree,dst=$worktree,rw=true")
done

for common_gitdir in "${COMMON_GITDIRS[@]}"; do
   # A common Git directory may already be covered by another selected
   # worktree's bind mount; avoid overlapping duplicate mounts.
   already_covered=false
   for worktree in "${WORKTREE_PATHS[@]}"; do
      case "$common_gitdir/" in
         "$worktree/"*) already_covered=true; break ;;
      esac
   done
   if [[ $already_covered == false ]]; then
      PODMAN_ARGS+=(--mount "type=bind,src=$common_gitdir,dst=$common_gitdir,rw=true")
   fi
done

env -u AGENT_VAULT_TOKEN podman "${PODMAN_ARGS[@]}" \
   quay.io/ckyrouac/ai-sandbox:latest \
   sleep infinity

env -u AGENT_VAULT_TOKEN podman exec "$FULL_SANDBOX_NAME" mkdir -p /tmp/runtime-sandbox /sandbox/.config
env -u AGENT_VAULT_TOKEN podman exec "$FULL_SANDBOX_NAME" chmod 700 /tmp/runtime-sandbox
env -u AGENT_VAULT_TOKEN podman cp "$HOME/.config/opencode" \
 "$FULL_SANDBOX_NAME:/sandbox/.config"
env -u AGENT_VAULT_TOKEN podman exec --user 0 "$FULL_SANDBOX_NAME" \
   chown -R 1000:1000 /sandbox/.config/opencode
