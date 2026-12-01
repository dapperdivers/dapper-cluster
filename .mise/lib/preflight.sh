# shellcheck shell=bash
# Shared precondition checks for the file tasks under .mise/tasks/.
# Sourced, not run: each function prints a clear message and exits non-zero on failure,
# the way a Taskfile `preconditions:` entry stops the task.

# die <message>: print to stderr and stop.
die() {
  echo "error: $*" >&2
  exit 1
}

# require_tools <tool>...: every tool is on PATH (Taskfile: `which <tool>...`).
require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "'$tool' is not on PATH"
  done
}

# require_kubeconfig: $KUBECONFIG names a file that exists (Taskfile: `test -f {{.KUBECONFIG}}`).
require_kubeconfig() {
  [[ -n "${KUBECONFIG:-}" ]] || die "KUBECONFIG is not set"
  [[ -f "$KUBECONFIG" ]] || die "kubeconfig not found: $KUBECONFIG"
}

# require_kubectl_plugin <plugin>: `kubectl <plugin> --version` works (krew plugins).
require_kubectl_plugin() {
  kubectl "$1" --version >/dev/null 2>&1 || die "kubectl plugin '$1' is not installed (kubectl krew install $1)"
}

# check <message> -- <command>...: run the command quietly; stop with the message if it fails.
check() {
  local msg=$1
  shift
  [[ "${1:-}" == "--" ]] && shift
  "$@" >/dev/null 2>&1 || die "$msg"
}
