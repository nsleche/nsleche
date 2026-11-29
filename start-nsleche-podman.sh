#!/usr/bin/env bash
set -Eeuo pipefail

# Start this script from anywhere. The repository is the directory containing this file,
# unless NSLECHE_DIR is set explicitly:
#   NSLECHE_DIR="$HOME/Projects/nsleche" ./start-nsleche-podman.sh

CONTAINER_NAME="nsleche-dev"
NODE_IMAGE="node:20-bookworm"
NODE_MODULES_VOLUME="nsleche_node_modules"
REPO_DIR="${NSLECHE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"

if ! command -v podman >/dev/null 2>&1; then
  echo "Error: Podman is not installed or is not on PATH." >&2
  echo "Install it with: brew install podman" >&2
  exit 1
fi

if [[ ! -f "$REPO_DIR/package.json" ]]; then
  echo "Error: Could not find package.json in: $REPO_DIR" >&2
  echo "Set NSLECHE_DIR to the cloned repository directory." >&2
  exit 1
fi

if [[ ! -f "$REPO_DIR/.env" ]]; then
  echo "Error: Missing $REPO_DIR/.env" >&2
  echo "Create it with, for example:" >&2
  echo "  REACT_APP_MIXPANEL_TOKEN=your_mixpanel_project_token" >&2
  exit 1
fi

# Podman on macOS runs containers inside a Linux virtual machine.
if ! podman machine inspect >/dev/null 2>&1; then
  echo "Creating the Podman machine..."
  podman machine init
fi

MACHINE_STATE="$(podman machine inspect --format '{{.State}}' 2>/dev/null || true)"
if [[ "$MACHINE_STATE" != "running" && "$MACHINE_STATE" != "Running" ]]; then
  echo "Starting the Podman machine..."
  podman machine start
fi

# Create a named volume for dependencies so node_modules stays inside Podman.
podman volume inspect "$NODE_MODULES_VOLUME" >/dev/null 2>&1 || \
  podman volume create "$NODE_MODULES_VOLUME" >/dev/null

# Use the Mac's existing SSH configuration and key read-only inside the container.
# This keeps SSH deployment and avoids relying on agent-socket forwarding through
# Podman's macOS Linux VM. No key is copied into the container.
PODMAN_SSH_ARGS=()
if [[ -d "$HOME/.ssh" ]]; then
  PODMAN_SSH_ARGS=(
    --volume "$HOME/.ssh:/root/.ssh:ro"
  )
else
  echo "Warning: $HOME/.ssh was not found; GitHub SSH pushes may fail." >&2
fi

if podman container exists "$CONTAINER_NAME"; then
  echo "Reusing existing container: $CONTAINER_NAME"
  podman start -ai "$CONTAINER_NAME"
  exit $?
fi

echo "Creating container: $CONTAINER_NAME"
podman run --name "$CONTAINER_NAME" \
  --interactive \
  --tty \
  --publish 3000:3000 \
  --volume "$REPO_DIR:/app" \
  --volume "$NODE_MODULES_VOLUME:/app/node_modules" \
  --workdir /app \
  --env-file "$REPO_DIR/.env" \
  --env HOST=0.0.0.0 \
  --env CHOKIDAR_USEPOLLING=true \
  --env GIT_SSH_COMMAND="ssh -F /dev/null" \
  "${PODMAN_SSH_ARGS[@]}" \
  "$NODE_IMAGE" \
  bash -lc '
    set -Eeuo pipefail
    if [[ ! -x node_modules/.bin/react-scripts ]]; then
      echo "Installing npm dependencies inside the container..."
      npm ci
    fi
    echo
    echo "Container is ready. Run: npm start"
    echo "Then open: http://localhost:3000"
    echo
    exec bash
  '
