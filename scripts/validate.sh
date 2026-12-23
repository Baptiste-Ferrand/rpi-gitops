#!/usr/bin/env bash
# Validation du dépôt : la même commande en local et dans la CI.
#   1. yamllint sur tout le dépôt
#   2. kustomize build de chaque dossier qui contient un kustomization.yaml
#   3. kubeconform (schémas Kubernetes de la version de k3s + CRD Argo CD / Sealed Secrets)
#   4. refus de tout Secret Kubernetes en clair (seuls les SealedSecret chiffrés sont admis)
set -euo pipefail
shopt -s nullglob

KUBECONFORM_VERSION="v0.8.0"
KUSTOMIZE_VERSION="v5.8.3"
# Version de k3s installée par Format-Server (roles/k3s/defaults/main.yml)
K8S_VERSION="1.37.4"
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="$ROOT/.tools"
cd "$ROOT"

case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) echo "Architecture non gérée : $(uname -m)" >&2; exit 1 ;;
esac

# Télécharge un binaire épinglé dans .tools/, après vérification de sa somme SHA-256.
install_tool() {
  local name=$1 version=$2 url=$3 sums_url=$4
  local asset bin tmp
  asset="$(basename "$url")"
  bin="$TOOLS/$name-$version"
  if [ ! -x "$bin" ]; then
    mkdir -p "$TOOLS"
    tmp="$(mktemp -d)"
    curl -fsSLo "$tmp/$asset" "$url"
    curl -fsSLo "$tmp/sums" "$sums_url"
    (cd "$tmp" && grep -E "[ *]${asset}\$" sums | sha256sum -c --quiet -)
    tar -xzf "$tmp/$asset" -C "$tmp" "$name"
    install -m 0755 "$tmp/$name" "$bin"
    rm -rf "$tmp"
  fi
  echo "$bin"
}

KUBECONFORM="$(install_tool kubeconform "$KUBECONFORM_VERSION" \
  "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM_VERSION}/kubeconform-linux-${ARCH}.tar.gz" \
  "https://github.com/yannh/kubeconform/releases/download/${KUBECONFORM_VERSION}/CHECKSUMS")"
KUSTOMIZE="$(install_tool kustomize "$KUSTOMIZE_VERSION" \
  "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${KUSTOMIZE_VERSION}/kustomize_${KUSTOMIZE_VERSION}_linux_${ARCH}.tar.gz" \
  "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${KUSTOMIZE_VERSION}/checksums.txt")"

echo "▶ yamllint"
if command -v yamllint >/dev/null; then
  yamllint .
else
  uvx yamllint==1.38.0 .
fi

RENDERED="$(mktemp -d)"
trap 'rm -rf "$RENDERED"' EXIT

echo "▶ kustomize build"
while IFS= read -r dir; do
  echo "  $dir"
  "$KUSTOMIZE" build "$dir" > "$RENDERED/${dir//\//_}.yaml"
done < <(find workloads platform -name kustomization.yaml -printf '%h\n' | sort)

FILES=(apps/*.yaml "$RENDERED"/*.yaml)
echo "▶ kubeconform (Kubernetes ${K8S_VERSION})"
if [ ${#FILES[@]} -eq 0 ]; then
  echo "  aucun manifeste à valider"
else
  "$KUBECONFORM" -strict -summary -kubernetes-version "$K8S_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" "${FILES[@]}"
fi

echo "▶ secrets en clair"
# Fichiers du dépôt + rendu kustomize (attrape aussi les secretGenerator)
mapfile -t ALL_YAML < <(find . -path ./.git -prune -o -path ./.tools -prune -o \
  -type f \( -name '*.yaml' -o -name '*.yml' \) -print)
if grep -lE '^kind:[[:space:]]*Secret[[:space:]]*$' "${ALL_YAML[@]}" "$RENDERED"/*.yaml /dev/null; then
  echo "✖ Secret Kubernetes en clair détecté (fichiers ci-dessus) : utiliser un SealedSecret (kubeseal)." >&2
  exit 1
fi
echo "  aucun"

echo "✔ Validation OK"
