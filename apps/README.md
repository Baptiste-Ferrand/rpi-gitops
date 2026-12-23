# apps/

Lu par l'application racine `root` (créée par Ansible) : **chaque fichier `.yaml` = une Application Argo CD**.
Argo CD ignore les autres fichiers (comme celui-ci).

Ajouter un fichier ici déploie l'application ; le retirer la supprime du cluster (hors volumes de données, voir
la convention « Données » du README principal). Modèle : section « Application type » du README principal.
