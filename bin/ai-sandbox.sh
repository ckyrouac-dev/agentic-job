#!/bin/bash

# Never trace commands: the Agent Vault token is inherited from the host
# environment and must not be printed by Bash xtrace.
set +x
set -euo pipefail

usage() {
   cat >&2 <<'EOF'
Usage: ai-sandbox.sh SANDBOX_NAME [WORKTREE_PATH ...]

Set AGENT_VAULT_TOKEN in the host environment; it is passed only to the final
container exec without putting the token value in the command line. The active
agent-vault process and its child processes can read the token. Each optional
worktree is mounted read-write at the same absolute path, so session libvirt can
access VM disk images there. Session libvirt runs QEMU with the invoking host
user's privileges.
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

if [[ -z ${AGENT_VAULT_TOKEN:-} ]]; then
   echo "AGENT_VAULT_TOKEN must be set in the host environment." >&2
   exit 2
fi

WORKTREE_ROOT_INPUT=${AI_SANDBOX_WORKTREE_ROOT:-"$HOME/projects"}
WORKTREE_ROOT=
if (($# > 0)); then
   if ! WORKTREE_ROOT=$(realpath -e -- "$WORKTREE_ROOT_INPUT") || [[ ! -d $WORKTREE_ROOT ]]; then
      echo "Worktree root does not exist or is not a directory: $WORKTREE_ROOT_INPUT" >&2
      exit 2
   fi
   if [[ $WORKTREE_ROOT == / ]]; then
      echo "Worktree root must not be /: $WORKTREE_ROOT_INPUT" >&2
      exit 2
   fi
fi

path_is_within_worktree_root() {
   if [[ $WORKTREE_ROOT == / ]]; then
      [[ $1 == /* ]]
   else
      [[ $1 == "$WORKTREE_ROOT" || $1 == "$WORKTREE_ROOT/"* ]]
   fi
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

for supplied_path in "$@"; do
   if ! worktree=$(realpath -e -- "$supplied_path") || [[ ! -d $worktree ]]; then
      echo "Invalid worktree path: $supplied_path" >&2
      exit 2
   fi
   if ! path_is_within_worktree_root "$worktree"; then
      echo "Worktree path is outside the allowed root ($WORKTREE_ROOT): $worktree" >&2
      exit 2
   fi
   if [[ $worktree == *,* ]]; then
      echo "Worktree paths containing commas cannot be passed to Podman's bind-mount syntax: $worktree" >&2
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
   if ! path_is_within_worktree_root "$common_gitdir"; then
      echo "The common Git directory is outside the allowed root ($WORKTREE_ROOT): $common_gitdir" >&2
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

if [[ ! -t 0 || ! -t 1 ]]; then
   echo "Cannot start sandbox: an interactive terminal is required for the final agent session." >&2
   exit 1
fi

env -u AGENT_VAULT_TOKEN podman "${PODMAN_ARGS[@]}" \
   quay.io/ckyrouac/ai-sandbox:latest \
   sleep infinity

env -u AGENT_VAULT_TOKEN podman exec "$FULL_SANDBOX_NAME" mkdir -p /tmp/runtime-sandbox /sandbox/.config
env -u AGENT_VAULT_TOKEN podman exec "$FULL_SANDBOX_NAME" chmod 700 /tmp/runtime-sandbox
env -u AGENT_VAULT_TOKEN podman cp "$HOME/.config/opencode" \
 "$FULL_SANDBOX_NAME:/sandbox/.config"
env -u AGENT_VAULT_TOKEN podman exec --user 0 "$FULL_SANDBOX_NAME" \
   chown -R 1000:1000 /sandbox/.config/opencode
podman exec --env AGENT_VAULT_TOKEN -it "$FULL_SANDBOX_NAME" \
   agent-vault vault run -- opencode --auto
