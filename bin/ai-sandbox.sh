#!/bin/bash

# Never trace commands: callers may have inherited secrets in the environment.
set +x
set -euo pipefail

usage() {
   cat >&2 <<'EOF'
Usage: ai-sandbox.sh SESSION_NAME --session-id NONCE32HEX --workspace-id HERDR_WS_ID \
        --worktree PROJECT_NAME CHECKOUT_PATH SOURCE_REPO_ROOT OWNER_MARKER_PATH [...]

Create and configure a detached Podman container. Worktrees must be linked
checkouts at ~/worktrees/<session>/<project>; each is mounted read-write at
/sandbox/<project>. The launcher mounts only each worktree's exact Git
administrative and common directories in addition to the checkout. It does
not start an agent or require a terminal or AGENT_VAULT_TOKEN. Session libvirt
runs QEMU with the invoking host user's privileges.
EOF
}

if (($# < 1)); then
   usage
   exit 2
fi

SESSION_NAME=$1
shift
if ((${#SESSION_NAME} > 64)); then
   echo 'Invalid session name: maximum length is 64 characters.' >&2
   exit 2
fi
if [[ ! $SESSION_NAME =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
   echo "Invalid session name: use letters, numbers, '.', '_' or '-' (starting with a letter or number)." >&2
   exit 2
fi

SESSION_ID=
WORKSPACE_ID=
SESSION_ID_SEEN=false
WORKSPACE_ID_SEEN=false
PROJECT_NAMES=()
CHECKOUT_INPUTS=()
SOURCE_ROOT_INPUTS=()
OWNER_MARKER_INPUTS=()

while (($# > 0)); do
   case "$1" in
      --session-id)
         (($# >= 2)) || { echo 'Missing value for --session-id' >&2; exit 2; }
         [[ $SESSION_ID_SEEN == false ]] || { echo 'Duplicate --session-id' >&2; exit 2; }
         SESSION_ID=$2
         SESSION_ID_SEEN=true
         shift 2
         ;;
      --workspace-id)
         (($# >= 2)) || { echo 'Missing value for --workspace-id' >&2; exit 2; }
         [[ $WORKSPACE_ID_SEEN == false ]] || { echo 'Duplicate --workspace-id' >&2; exit 2; }
         WORKSPACE_ID=$2
         WORKSPACE_ID_SEEN=true
         shift 2
         ;;
      --worktree)
         (($# >= 5)) || { echo 'Usage: --worktree PROJECT_NAME CHECKOUT_PATH SOURCE_REPO_ROOT OWNER_MARKER_PATH' >&2; exit 2; }
         PROJECT_NAMES+=("$2")
         CHECKOUT_INPUTS+=("$3")
         SOURCE_ROOT_INPUTS+=("$4")
         OWNER_MARKER_INPUTS+=("$5")
         shift 5
         ;;
      *)
         echo "Unknown argument: $1" >&2
         usage
         exit 2
         ;;
   esac
done

if [[ $SESSION_ID_SEEN != true || ! $SESSION_ID =~ ^[a-f0-9]{32}$ ]]; then
   echo 'A session ID of exactly 32 lowercase hexadecimal characters is required.' >&2
   exit 2
fi
if [[ $WORKSPACE_ID_SEEN != true || -z $WORKSPACE_ID || $WORKSPACE_ID == *[[:cntrl:]]* ]]; then
   echo 'A non-empty Herdr workspace ID without control characters is required.' >&2
   exit 2
fi
if ((${#PROJECT_NAMES[@]} == 0)); then
   echo 'At least one --worktree record is required.' >&2
   exit 2
fi

if [[ -z ${HOME:-} ]] || ! HOME_CANONICAL=$(realpath -e -- "$HOME") || [[ ! -d $HOME_CANONICAL ]]; then
   echo 'Cannot resolve HOME to an existing directory.' >&2
   exit 2
fi
EXPECTED_SESSION_ROOT="$HOME_CANONICAL/worktrees/$SESSION_NAME"
if ! SESSION_ROOT=$(realpath -e -- "$EXPECTED_SESSION_ROOT") || [[ ! -d $SESSION_ROOT || $SESSION_ROOT != "$EXPECTED_SESSION_ROOT" ]]; then
   echo "Session worktree directory must exist at $EXPECTED_SESSION_ROOT." >&2
   exit 2
fi

WORKTREE_PROJECTS=()
WORKTREE_PATHS=()
SOURCE_REPO_ROOTS=()
OWNER_MARKER_PATHS=()
WORKTREE_GITDIRS=()
WORKTREE_COMMON_GITDIRS=()
MOUNTED_GITDIRS=()

path_is_mounted_gitdir() {
   local candidate
   for candidate in "${MOUNTED_GITDIRS[@]}"; do
      [[ $candidate == "$1" ]] && return 0
   done
   return 1
}

validate_mount_path() {
   local path=$1 description=$2
   if [[ $path == *,* || $path == *'"'* || $path == *[[:cntrl:]]* ]]; then
      echo "$description contains a comma, control character, or double quote and cannot be mounted safely: $path" >&2
      exit 2
   fi
}

for i in "${!PROJECT_NAMES[@]}"; do
   project=${PROJECT_NAMES[$i]}
   checkout_input=${CHECKOUT_INPUTS[$i]}
   source_root_input=${SOURCE_ROOT_INPUTS[$i]}
   marker_input=${OWNER_MARKER_INPUTS[$i]}

   if [[ ! $project =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ || $project == . || $project == .. ]]; then
      echo "Invalid project name: $project" >&2
      exit 2
   fi
   if [[ $project == AGENTS.md ]]; then
      echo 'Reserved project name: AGENTS.md conflicts with the generated /sandbox/AGENTS.md file.' >&2
      exit 2
   fi
   for ((j = 0; j < i; j++)); do
      if [[ ${PROJECT_NAMES[$j]} == "$project" ]]; then
         echo "Duplicate project name: $project" >&2
         exit 2
      fi
   done

   expected_checkout="$SESSION_ROOT/$project"
   if [[ $checkout_input != /* ]] || ! checkout=$(realpath -e -- "$checkout_input") || \
      [[ ! -d $checkout || $checkout != "$expected_checkout" || $checkout_input != "$checkout" ]]; then
      echo "Checkout must be the canonical linked worktree at $expected_checkout." >&2
      exit 2
   fi
   validate_mount_path "$checkout" 'Checkout path'

   if [[ $source_root_input != /* ]] || ! source_root=$(realpath -e -- "$source_root_input") || \
      [[ ! -d $source_root || $source_root != "$source_root_input" ]]; then
      echo "Source repository root must be an existing canonical directory: $source_root_input" >&2
      exit 2
   fi
   validate_mount_path "$source_root" 'Source repository root'

   # A linked worktree has a .git pointer file and a distinct administrative
   # directory. Reject ordinary checkouts so every record has auditable owner
   # metadata and can be remapped independently under /sandbox.
   if [[ ! -f $checkout/.git || -L $checkout/.git ]]; then
      echo "Checkout is not a linked Git worktree: $checkout" >&2
      exit 2
   fi
   if ! top_level=$(git -C "$checkout" rev-parse --show-toplevel 2>/dev/null) || \
      ! top_level=$(realpath -e -- "$top_level") || [[ $top_level != "$checkout" ]]; then
      echo "Not a Git worktree root: $checkout" >&2
      exit 2
   fi
   if ! source_top_level=$(git -C "$source_root" rev-parse --show-toplevel 2>/dev/null) || \
      ! source_top_level=$(realpath -e -- "$source_top_level") || [[ $source_top_level != "$source_root" ]]; then
      echo "Source repository root is not a Git repository root: $source_root" >&2
      exit 2
   fi

   if ! worktree_gitdir=$(git -C "$checkout" rev-parse --absolute-git-dir 2>/dev/null) || \
      ! worktree_gitdir=$(realpath -e -- "$worktree_gitdir") || [[ ! -d $worktree_gitdir ]]; then
      echo "Cannot resolve the Git administrative directory for: $checkout" >&2
      exit 2
   fi
   case "$worktree_gitdir/" in
      "$checkout/"*)
         echo "Checkout does not have a standalone linked-worktree Git directory: $checkout" >&2
         exit 2
         ;;
   esac
   if ! common_gitdir=$(git -C "$checkout" rev-parse --git-common-dir 2>/dev/null); then
      echo "Cannot determine the common Git directory for: $checkout" >&2
      exit 2
   fi
   if [[ $common_gitdir != /* ]]; then
      common_gitdir="$checkout/$common_gitdir"
   fi
   if ! common_gitdir=$(realpath -e -- "$common_gitdir") || [[ ! -d $common_gitdir ]]; then
      echo "Cannot resolve the common Git directory for: $checkout" >&2
      exit 2
   fi
   case "$worktree_gitdir/" in
      "$common_gitdir/worktrees/"*) ;;
      *)
         echo "Git administrative directory is not derived from the declared common Git directory: $checkout" >&2
         exit 2
         ;;
   esac
   if [[ ! -f $worktree_gitdir/gitdir ]] || \
      ! IFS= read -r gitdir_backlink < "$worktree_gitdir/gitdir" || \
      [[ $gitdir_backlink != "$checkout/.git" ]]; then
      echo "Git administrative directory does not point back to the exact checkout: $checkout" >&2
      exit 2
   fi
   if ! source_common_gitdir=$(git -C "$source_root" rev-parse --git-common-dir 2>/dev/null); then
      echo "Cannot determine the common Git directory for source repository: $source_root" >&2
      exit 2
   fi
   if [[ $source_common_gitdir != /* ]]; then
      source_common_gitdir="$source_root/$source_common_gitdir"
   fi
   if ! source_common_gitdir=$(realpath -e -- "$source_common_gitdir") || \
      [[ $common_gitdir != "$source_common_gitdir" ]]; then
      echo "Checkout does not belong to the declared source repository: $checkout" >&2
      exit 2
   fi
   validate_mount_path "$worktree_gitdir" 'Worktree Git administrative directory'
   validate_mount_path "$common_gitdir" 'Common Git directory'

   expected_marker="$worktree_gitdir/.herdr-sessionizer-owner"
   if [[ $marker_input != "$expected_marker" || -L $marker_input || ! -f $marker_input ]] || \
      ! marker_size=$(stat -c '%s' -- "$marker_input") || \
      [[ ! $marker_size =~ ^[0-9]+$ || $marker_size != 33 ]] || \
      ! printf '%s\n' "$SESSION_ID" | cmp -s -- - "$marker_input"; then
      echo "Owner marker does not match the exact linked-worktree Git administrative directory: $checkout" >&2
      exit 2
   fi
   validate_mount_path "$marker_input" 'Owner marker path'

   WORKTREE_PROJECTS+=("$project")
   WORKTREE_PATHS+=("$checkout")
   SOURCE_REPO_ROOTS+=("$source_root")
   OWNER_MARKER_PATHS+=("$marker_input")
   WORKTREE_GITDIRS+=("$worktree_gitdir")
   WORKTREE_COMMON_GITDIRS+=("$common_gitdir")
   for gitdir in "$worktree_gitdir" "$common_gitdir"; do
      if ! path_is_mounted_gitdir "$gitdir"; then
         MOUNTED_GITDIRS+=("$gitdir")
      fi
   done
done

if [[ ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then
   echo "Cannot start sandbox: /dev/fuse is unavailable or not accessible to this user; rootless nested Podman requires it." >&2
   exit 1
fi

is_safe_libvirt_directory() {
   local directory=$1 metadata owner mode
   [[ -d $directory && ! -L $directory ]] || return 1
   metadata=$(stat -c '%u %a' -- "$directory" 2>/dev/null) || return 1
   read -r owner mode <<< "$metadata"
   [[ $owner == "$HOST_UID" && $mode =~ ^[0-7]{1,4}$ ]] || return 1
   (( (8#$mode & 0022) == 0 ))
}

LIBVIRT_SOCKET=
if [[ -n ${XDG_RUNTIME_DIR:-} ]] && \
   HOST_RUNTIME_DIR=$(realpath -e -- "$XDG_RUNTIME_DIR" 2>/dev/null) && \
   HOST_UID=$(id -u 2>/dev/null) && is_safe_libvirt_directory "$HOST_RUNTIME_DIR"; then
   LIBVIRT_DIR="$HOST_RUNTIME_DIR/libvirt"
   if canonical_libvirt_dir=$(realpath -e -- "$LIBVIRT_DIR" 2>/dev/null) && \
      [[ $canonical_libvirt_dir == "$LIBVIRT_DIR" ]] && \
      is_safe_libvirt_directory "$canonical_libvirt_dir"; then
      for socket_name in virtqemud-sock libvirt-sock; do
         socket_candidate="$LIBVIRT_DIR/$socket_name"
         if [[ -S $socket_candidate && ! -L $socket_candidate ]]; then
            if ! socket_uid=$(stat -c '%u' -- "$socket_candidate" 2>/dev/null) || [[ $socket_uid != "$HOST_UID" ]]; then
               continue
            fi
            if ! canonical_socket=$(realpath -e -- "$socket_candidate" 2>/dev/null) || \
               [[ $canonical_socket != "$LIBVIRT_DIR/$socket_name" ]]; then
               continue
            fi
            # Podman's mount syntax is comma-delimited and the URI/args are
            # quoted for a shell, so reject paths that cannot be represented
            # safely instead of trying to escape them.
            if [[ $canonical_socket == *,* || $canonical_socket == *'"'* ]]; then
               continue
            fi
            LIBVIRT_SOCKET=$canonical_socket
            break
         fi
      done
   fi
fi

# Keep every Podman command isolated from a caller's Agent Vault token.
podman_without_secrets() {
   env -u AGENT_VAULT_TOKEN podman "$@"
}

# Resolve the mutable tag once, then use the immutable local image ID for both
# the identity preflight and the long-running container. Pull only when the
# default image is not already present locally.
SANDBOX_IMAGE=quay.io/ckyrouac/ai-sandbox:latest
if podman_without_secrets image exists "$SANDBOX_IMAGE"; then
   :
else
   image_exists_status=$?
   if ((image_exists_status != 1)); then
      echo "Cannot check whether the sandbox image is present locally: $SANDBOX_IMAGE" >&2
      exit 1
   fi
   if ! podman_without_secrets pull "$SANDBOX_IMAGE"; then
      echo "Cannot pull the sandbox image: $SANDBOX_IMAGE" >&2
      exit 1
   fi
fi

if ! SANDBOX_IMAGE_ID=$(podman_without_secrets image inspect --format '{{.Id}}' "$SANDBOX_IMAGE"); then
   echo "Cannot resolve the sandbox image to a local image ID: $SANDBOX_IMAGE" >&2
   exit 1
fi
if [[ $SANDBOX_IMAGE_ID =~ ^(sha256:)?([a-f0-9]{64})$ ]]; then
   SANDBOX_IMAGE_ID=${BASH_REMATCH[2]}
else
   echo 'Podman returned an invalid immutable sandbox image ID.' >&2
   exit 1
fi

if ! SANDBOX_IDENTITY=$(podman_without_secrets run --rm --entrypoint /bin/sh \
   "$SANDBOX_IMAGE_ID" -c "printf '%s:%s\\n' \"\$(id -u sandbox)\" \"\$(id -g sandbox)\""); then
   echo 'Cannot determine the sandbox user numeric UID:GID from the resolved image.' >&2
   exit 1
fi
if [[ ! $SANDBOX_IDENTITY =~ ^([0-9]+):([0-9]+)$ ]]; then
   echo 'The resolved image returned an invalid numeric sandbox UID:GID.' >&2
   exit 1
fi
SANDBOX_UID=${BASH_REMATCH[1]}
SANDBOX_GID=${BASH_REMATCH[2]}
if [[ $SANDBOX_UID =~ ^0+$ || $SANDBOX_GID =~ ^0+$ ]]; then
   echo 'The sandbox UID and GID must both be non-root.' >&2
   exit 1
fi

FULL_SANDBOX_NAME="ai-sandbox-$SESSION_NAME"
LIBVIRT_CONTAINER_SOCKET=/sandbox/.local/run/libvirt/session.sock
AGENT_VAULT_ADDR=http://host.containers.internal:14321
PODMAN_ARGS=(
   run -d
   --name "$FULL_SANDBOX_NAME"
   --user sandbox
   "--userns=keep-id:uid=$SANDBOX_UID,gid=$SANDBOX_GID"
   --tmpfs /tmp
   --workdir /sandbox
   --device /dev/fuse
   --env AGENT_VAULT_ADDR="$AGENT_VAULT_ADDR"
   --env AGENT_VAULT_VAULT=default
   --env GIT_CONFIG_COUNT=2
   --env GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf
   --env GIT_CONFIG_VALUE_0=git@github.com:
   --env GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf
   --env GIT_CONFIG_VALUE_1=ssh://git@github.com/
   --env OPENAI_API_KEY=dummy
   --env ATLASSIAN_MCP_TOKEN=dummy
   --env XDG_RUNTIME_DIR=/tmp/runtime-sandbox
   --label 'io.herdr-sessionizer.owner=herdr-sessionizer'
   --label 'io.herdr-sessionizer.schema=v2'
   --label "io.herdr-sessionizer.session-id=$SESSION_ID"
   --label "io.herdr-sessionizer.workspace-id=$WORKSPACE_ID"
   --label "io.herdr-sessionizer.worktree-count=${#WORKTREE_PROJECTS[@]}"
)

if [[ -n $LIBVIRT_SOCKET ]]; then
   # This read-only socket still grants the full qemu:///session API
   # privileges; only expose it when a safe user-session socket is available.
   PODMAN_ARGS+=(
      --env "LIBVIRT_DEFAULT_URI=qemu+unix:///session?socket=$LIBVIRT_CONTAINER_SOCKET"
      --mount "type=bind,src=$LIBVIRT_SOCKET,dst=$LIBVIRT_CONTAINER_SOCKET,ro=true"
   )
fi

for i in "${!WORKTREE_PROJECTS[@]}"; do
   PODMAN_ARGS+=(
      --label "io.herdr-sessionizer.worktree.$i.project-name=${WORKTREE_PROJECTS[$i]}"
      --label "io.herdr-sessionizer.worktree.$i.checkout-path=${WORKTREE_PATHS[$i]}"
      --label "io.herdr-sessionizer.worktree.$i.source-repo-root=${SOURCE_REPO_ROOTS[$i]}"
      --label "io.herdr-sessionizer.worktree.$i.git-dir=${WORKTREE_GITDIRS[$i]}"
      --label "io.herdr-sessionizer.worktree.$i.git-common-dir=${WORKTREE_COMMON_GITDIRS[$i]}"
      --label "io.herdr-sessionizer.worktree.$i.owner-marker-path=${OWNER_MARKER_PATHS[$i]}"
   )
done

for i in "${!WORKTREE_PATHS[@]}"; do
   PODMAN_ARGS+=(--mount "type=bind,src=${WORKTREE_PATHS[$i]},dst=/sandbox/${WORKTREE_PROJECTS[$i]},rw=true,relabel=shared")
done

for gitdir in "${MOUNTED_GITDIRS[@]}"; do
   PODMAN_ARGS+=(--mount "type=bind,src=$gitdir,dst=$gitdir,rw=true,relabel=shared")
done

podman_without_secrets "${PODMAN_ARGS[@]}" \
   "$SANDBOX_IMAGE_ID" \
   sleep infinity

podman_without_secrets exec "$FULL_SANDBOX_NAME" mkdir -p /tmp/runtime-sandbox /sandbox/.config
podman_without_secrets exec "$FULL_SANDBOX_NAME" chmod 700 /tmp/runtime-sandbox
podman_without_secrets cp "$HOME/.config/opencode" \
   "$FULL_SANDBOX_NAME:/sandbox/.config"
podman_without_secrets exec --user 0 "$FULL_SANDBOX_NAME" \
   chown -R "$SANDBOX_UID:$SANDBOX_GID" /sandbox/.config/opencode

# Make the selected worktrees discoverable to agents. Project names have been
# validated above, and are emitted as data on stdin rather than interpolated
# into a shell command. Write in /sandbox as the sandbox user, then rename the
# same-directory temporary file so readers never observe a partial document.
if ! {
   printf '# Sandbox projects\n\nSelected project checkouts:\n\n'
   for project in "${WORKTREE_PROJECTS[@]}"; do
      printf -- '- `/sandbox/%s`\n' "$project"
   done
} | podman_without_secrets exec --user sandbox -i "$FULL_SANDBOX_NAME" sh -c '
   set -eu
   umask 077
   tmp=$(mktemp /sandbox/.AGENTS.md.XXXXXX)
   trap '\''rm -f -- "$tmp"'\'' EXIT
   cat > "$tmp"
   mv -fT -- "$tmp" /sandbox/AGENTS.md
   trap - EXIT
'; then
   echo 'Failed to create /sandbox/AGENTS.md in the new sandbox container.' >&2
   exit 1
fi
