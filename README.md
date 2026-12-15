Ce que Microsoft doit corriger (Actions correctives)
A. Correction immédiate (RDAgent)
1. Ajouter un mécanisme de crash-recovery : Si RDAgent détecte une corruption mémoire interne, il doit s’auto-redémarrer en mode « safe » avec un état minimal (feature flags désactivés), sans nécessiter d’intervention humaine.
2. Isolation mémoire (sandbox) : Exécuter RDAgent dans un processus isolé (container, cgroup avec limite mémoire) pour qu’un crash n’affecte pas l’hôte entier.
3. Watchdog externe : Un processus indépendant surveille RDAgent et le relance en cas de crash, avec un backoff exponentiel.
B. Correction de la cause racine
1. Audit de code C/C++ : Rechercher les UAF, buffer overflows, race conditions via des outils comme AddressSanitizer, Valgrind, ThreadSanitizer. Ajouter des tests de fuzzing.
2. Verrouillage des structures d’état : Toute structure partagée entre threads doit être protégée par un mutex ou un mécanisme lock-free correct.
3. Validation des changements de configuration : Toute modification de configuration doit passer par un test en canary ring avec vérification mémoire.
C. Correction de la propagation multi-régions
1. Déploiement progressif avec vérification de santé : Ne pas passer à la vague suivante tant que la vague précédente n’a pas maintenu 99.9% de santé pendant 24h.
2. Rollback automatique : Si le taux de crash dépasse un seuil, rollback automatique vers la version précédente.
3. Isolation des régions : Un changement de configuration ne doit jamais être global. Chaque région doit avoir sa propre configuration, validée indépendamment.
D. Correction de la reprise
1. Automatisation complète de la réparation : Un script (ou un orchestrateur) qui détecte les nœuds unhealthy, exécute la procédure de nettoyage, redémarre, et vérifie l’état. Zéro intervention humaine.
2. Parallélisation de la réparation : Réparer plusieurs nœuds en parallèle, avec un ordonnancement par graphe de dépendances.
3. File d’attente prioritaire : Les nœuds critiques (ceux qui supportent les services d’enregistrement, les bases de données) doivent être réparés en priorité.
