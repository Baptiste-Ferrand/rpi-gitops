# rpi-gitops

Applications du Raspberry Pi (`ssh.coak.fr`), déployées par **Argo CD** sur **k3s**.

Le socle n'est pas ici : système, pare-feu, k3s, Argo CD et l'application racine sont installés par Ansible
depuis [Format-Server](https://github.com/Baptiste-Ferrand/Format-Server).

| Outil | Responsabilité |
|---|---|
| Ansible ([Format-Server](https://github.com/Baptiste-Ferrand/Format-Server)) | Raspberry Pi, k3s, Traefik, Argo CD, application racine `root` |
| Argo CD (ce dépôt) | Applications et leurs dépendances dans Kubernetes |

| Service | Accès |
|---|---|
| Argo CD | <https://argocd.coak.fr> |
| Grafana | <https://grafana.coak.fr> (identifiants : SealedSecret `monitoring/grafana-admin`) |
| Logs (Loki) | dans Grafana : menu *Explore*, source *Loki* (ex. `{namespace="temp-cleaner"}`), et tableau de bord *Temp-Cleaner*. Loki n'est pas exposé ; rétention 7 jours |
| Prometheus | non exposé : `kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090` |
| Portfolio | <https://whoami.coak.fr> |
| Carte interactive (FOR ENGAGEMENT) | <https://for-engagement.coak.fr> |
| Track&Train pré-prod — front | <https://pre-prod.trackntrain.fr> |
| Track&Train pré-prod — API | <https://api-pre-prod.trackntrain.fr> (documentation : `/docs`) |
| Track&Train pré-prod — MinIO (API S3) | <https://minio.trackntrain.fr> : lecture publique des images, sans listage |
| Track&Train pré-prod — console MinIO, PostgreSQL | non exposés : `kubectl port-forward -n trackntrain-pre-prod svc/minio 9001` ou `svc/postgres 5432` (secrets dans `~/.rpi-secrets/trackntrain-pre-prod/`) |
| WDAWT dev — front | <https://wdawt-dev.coak.fr> (version déployée : `/health/live`) |
| WDAWT dev — API | <https://api-wdawt-dev.coak.fr> (documentation : `/docs`, version déployée : `/health/live`) |
| WDAWT dev — images (API S3) | <https://s3-wdawt-dev.coak.fr> : lecture publique des images, sans listage |
| WDAWT dev — console MinIO, PostgreSQL | non exposés : `kubectl port-forward -n wdawt-dev svc/minio 9001` ou `svc/postgres 5432` (secrets dans `~/.rpi-secrets/wdawt-dev/`) |

## Fonctionnement

L'application racine `root`, créée par Ansible, lit le dossier [`apps/`](apps/) de la branche `main` :
**chaque fichier = une Application Argo CD** (« app of apps »). Synchronisation automatique, avec suppression
des ressources retirées du dépôt (`prune`) et correction des modifications faites à la main (`selfHeal`).

> **Une fusion sur `main` est un déploiement.** Argo CD relit le dépôt toutes les 3 minutes environ.

## Arborescence

```
apps/          1 fichier = 1 Application Argo CD (lu par l'app racine)
platform/      réglages (values) des charts Helm externes : sealed-secrets, image-updater, monitoring, logging (Loki, Alloy)
workloads/     applications maison, en Kustomize (un dossier par application)
               base/ + overlays/<environnement>/ quand l'application a plusieurs environnements
scripts/       validate.sh : validation, identique en local et en CI
```

## Workflow

1. Branche de travail depuis `main`.
2. Valider en local : `./scripts/validate.sh`
3. Pull Request vers `main` : la CI ([`ci.yml`](.github/workflows/ci.yml)) lance la même validation.
4. Fusion : Argo CD déploie.

`validate.sh` vérifie :

- le format YAML (`yamllint`) ;
- que chaque dossier Kustomize se construit (`kustomize build`) ;
- les manifestes avec les schémas de la version de k3s et des CRD Argo CD / Sealed Secrets (`kubeconform`) ;
- **qu'aucun `Secret` Kubernetes en clair n'est présent** (fichier ou `secretGenerator`).

Les outils (`kubeconform`, `kustomize`) sont téléchargés en version figée dans `.tools/`, après vérification de leur
somme SHA-256. `yamllint` est pris dans le `PATH`, sinon lancé via `uvx`.

## Conventions

**Secrets.** Uniquement des `SealedSecret` chiffrés avec `kubeseal` : ils ne sont lisibles que par le contrôleur
du cluster, le dépôt peut donc rester public. Ne jamais committer de secret en clair, même temporairement :
l'historique Git le garderait.

Chiffrer un secret, depuis la racine du dépôt (aucun accès au cluster nécessaire : `kubeseal` utilise le certificat
public [`platform/sealed-secrets/pub-cert.crt`](platform/sealed-secrets/pub-cert.crt)) :

```bash
# Valeurs en clair HORS du dépôt, un fichier KEY=valeur par secret
mkdir -p -m 700 ~/.rpi-secrets
$EDITOR ~/.rpi-secrets/mon-secret.env

kubectl create secret generic mon-secret -n mon-app \
    --from-env-file="$HOME/.rpi-secrets/mon-secret.env" --dry-run=client -o yaml \
  | kubeseal --cert platform/sealed-secrets/pub-cert.crt -o yaml \
  > workloads/mon-app/mon-secret.sealedsecret.yaml
```

Un SealedSecret n'est déchiffrable que sous **son nom et son namespace** : renommer ou déplacer le secret oblige à
le rechiffrer. La clé privée du contrôleur est sauvegardée dans le vault de Format-Server (rôle `sealed_secrets`) ;
le contrôleur ne la renouvelle pas automatiquement.

**Namespaces.** Un namespace par application, créé par Argo CD (`CreateNamespace=true`).

**Exposition.** Ingress Traefik en HTTPS avec certificat Let's Encrypt :

```yaml
metadata:
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
    traefik.ingress.kubernetes.io/router.tls.certresolver: letsencrypt
```

L'enregistrement DNS du domaine doit exister **avant** la fusion : chaque échec de validation compte dans les
limites de Let's Encrypt.

**Données.** Les volumes persistants (PVC) portent l'annotation suivante, pour qu'Argo CD ne les supprime jamais,
même si l'application est retirée du dépôt :

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-options: Prune=false,Delete=false
```

**Application type.** Modèle d'un fichier de `apps/` :

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: mon-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Baptiste-Ferrand/rpi-gitops.git
    targetRevision: main
    path: workloads/mon-app
  destination:
    server: https://kubernetes.default.svc
    namespace: mon-app
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
    retry:
      limit: 5
      backoff:
        duration: 30s
        factor: 2
        maxDuration: 5m
```
