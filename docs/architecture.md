# Architecture de la plateforme

Version 1.6 du 20/12/2026. Ce document décrit l'architecture technique de la plateforme et justifie les choix de conception. Il complète le cahier des charges (`docs/specifications.md`) et l'étude de l'API (`docs/api_study.md`).

## Vue d'ensemble

La plateforme suit une approche **ELT** : les données sont extraites de la source, chargées telles quelles dans l'entrepôt, puis transformées à l'intérieur de celui-ci.

| Étape | Outil | Rôle |
|---|---|---|
| Extraction et chargement | Python | Récupère les données de consommation et de production d'électricité publiées par éCO2mix (API ODRÉ) et les charge dans la couche RAW. |
| Stockage | PostgreSQL | Entrepôt organisé en trois schémas (voir ci-dessous). |
| Transformation | dbt | Construit les couches staging et analytics à partir de RAW. |
| Orchestration | Airflow | Planifie et enchaîne les traitements. |
| Restitution | Power BI | Tableau de bord : consommation, production, intensité carbone et prévisions. |

L'entrepôt PostgreSQL comporte un schéma par couche :

- `raw` : copie fidèle des données reçues de la source ;
- `staging` : données typées, nettoyées et dédoublonnées ;
- `analytics` : tables prêtes pour l'analyse et Power BI.

À ce jour, toutes les étapes sont réalisées : la couche RAW, l'extraction et le chargement, les couches staging et analytics, l'orchestration et la restitution. L'historique de cinq ans est chargé, le pipeline s'exécute chaque jour, et le tableau de bord Power BI présente les indicateurs.

## Couche RAW

### Rôle

RAW conserve une copie fidèle de ce que l'API a renvoyé. C'est le filet de sécurité de la plateforme : si une transformation est fausse, staging et analytics sont reconstruits à partir de RAW, sans rappeler l'API. RAW ne nettoie, ne corrige et ne supprime rien, y compris les lignes connues comme erronées (lignes fantômes de mars). En résumé : **RAW garde, staging décide.**

### Tables

| Table | Une ligne représente | Clé |
|---|---|---|
| `raw.lots_ingestion` | un chargement : un jeu de données et une fenêtre de temps | `lot_id`, attribué par PostgreSQL |
| `raw.eco2mix_national` | un enregistrement de la source, dans sa dernière version reçue | `(jeu, date_locale, heure_locale)` |

Chaque ligne de données porte le numéro du dernier lot qui l'a écrite (`lot_id`), sa date d'insertion (`insere_le`) et sa date de dernière modification (`modifie_le`, vide si la ligne n'a jamais changé). La fenêtre extraite est enregistrée une seule fois, dans le lot, au lieu d'être répétée sur chaque ligne. Le script de création est `database/init/01_raw.sql`.

### Décisions

- **Format JSONB.** Chaque enregistrement est stocké tel que reçu, dans une colonne `payload` de type JSONB, plutôt que dans des colonnes typées. Les types de la source ne sont pas fiables (valeur `"ND"`, champs `text` ou `int` selon le jeu), et les deux jeux n'ont pas les mêmes champs. Une colonne typée ferait échouer le chargement, alors qu'avec JSONB le chargement continue de fonctionner même si RTE ajoute un champ. Le typage est fait en staging (RG13). JSONB est préféré à JSON, car son stockage binaire permet de le comparer et de l'indexer.
- **Clé `(jeu, date_locale, heure_locale)` plutôt que `date_heure`.** Chaque année en mars, la source publie 4 lignes « fantômes » dont la `date_heure` est identique à celle de vraies lignes (20 doublons sur 5 ans) : `date_heure` n'est donc pas unique. Le jeu fait partie de la clé, car un même quart d'heure peut exister dans `tr` puis dans `cons-def`. Les colonnes de la clé sont typées (`date`, `time`) : une clé invalide fait échouer le chargement au lieu d'enregistrer une ligne inutilisable.
- **Idempotence par upsert avec détection de changement.** Le chargement utilise `INSERT … ON CONFLICT … DO UPDATE`. Les nouvelles lignes sont insérées, les lignes modifiées par la source sont mises à jour, et les lignes identiques ne sont pas touchées (`WHERE payload IS DISTINCT FROM …`). Relancer un chargement est donc sans danger et ne réécrit rien inutilement.
- **Un lot = une transaction.** Les données d'un lot sont écrites entièrement ou pas du tout : un chargement interrompu n'en laisse aucune partie. Le carnet `raw.lots_ingestion` est écrit hors de cette transaction, pour que la trace d'un échec survive à l'annulation.

### Validation

Tests manuels réalisés le 14/11/2026 sur PostgreSQL 18.7 :

| Test | Résultat |
|---|---|
| Statut invalide, fenêtre inversée, lot inexistant | Refusés par les contraintes (`CHECK`, clé étrangère). |
| Premier chargement de 3 lignes | `INSERT 0 3` |
| Rechargement des 3 lignes, dont une corrigée par la source | `INSERT 0 1` : les 2 lignes identiques sont ignorées, seule la ligne corrigée est modifiée. |
| Chargement annulé par `ROLLBACK` | Aucune donnée écrite ; le lot est enregistré avec le statut `echec`. |

## Extraction et chargement

### Rôle

Le code Python du dossier `ingestion/src` télécharge les données de l'API par fenêtres mensuelles et les écrit dans la couche RAW, à raison d'un lot par fenêtre. Il se lance avec une commande qui reçoit un jeu de données et une période :

```bash
python ingestion/src/pipeline.py eco2mix-national-cons-def 2021-11 2026-08
```

L'option `--recent N` remplace la période. La commande demande alors à l'API la dernière date publiée du jeu, puis relit les N mois qui se terminent à cette date, en heure de Paris :

```bash
python ingestion/src/pipeline.py eco2mix-national-cons-def --recent 12
```

Les paramètres de connexion à PostgreSQL sont lus dans les variables d'environnement `POSTGRES_*`. En local, elles viennent du fichier `.env`, qui n'est pas versionné ; `.env.example` en donne le modèle.

### Modules

| Module | Responsabilité |
|---|---|
| `extract.py` | Découpe une période en fenêtres mensuelles `[début, fin[` et calcule le mois situé N mois plus tôt. |
| `api_client.py` | Télécharge une fenêtre par l'endpoint d'export de l'API et demande la dernière date publiée d'un jeu. Toutes les requêtes bénéficient des mêmes nouvelles tentatives. |
| `load.py` | Écrit dans RAW : ouverture du lot, upsert des lignes, fermeture du lot. |
| `pipeline.py` | Enchaîne téléchargement et écriture pour chaque fenêtre, tient le carnet des lots et fournit la commande. |

Seul `pipeline.py` connaît les autres modules : `api_client.py` ignore tout de la base, et `load.py` ignore tout de l'API. Chaque module peut ainsi être testé seul.

### Décisions

- **Fenêtres mensuelles en heure de Paris.** Chaque fenêtre va de minuit le 1er du mois (inclus) à minuit le 1er du mois suivant (exclu), heure de Paris. Deux fenêtres voisines se touchent sans se chevaucher : aucune ligne n'est perdue ni lue deux fois. L'endpoint d'export n'est pas limité à 10 000 lignes, contrairement à la pagination de `/records`, et un mois (environ 3 000 lignes) donne un lot de taille raisonnable. Le premier mois est chargé en entier, ce qui couvre la fenêtre de référence, qui commence le 7 novembre 2021.
- **Nouvelles tentatives ciblées.** Une erreur temporaire (statut 429, 500, 502, 503 ou 504, délai dépassé, connexion impossible) donne lieu à de nouvelles tentatives, jusqu'à 3 essais au total, après 2 s puis 4 s d'attente. Si l'API envoie l'en-tête `Retry-After`, son délai est respecté. Les autres erreurs 4xx ne sont pas retentées : elles signalent une requête incorrecte, qu'un nouvel essai ne corrigerait pas. Chaque requête HTTP est limitée à 60 s, et la connexion à la base à 10 s : le pipeline n'attend jamais indéfiniment.
- **Une fenêtre vide est un échec.** Une réponse `200` ne garantit pas la présence des données. Le 17/11/2026, lors d'un essai de chargement complet, l'API a répondu `200` avec une liste vide pour 11 mois de `cons-def`, entre 16:06:19 et 16:06:55 UTC. La source retraitait alors le jeu : ses métadonnées indiquent une republication à 16:07:14 UTC. Quelques minutes plus tard, ces mois étaient complets. Sans contrôle, ces lots auraient été enregistrés en succès, et les mois auraient manqué sans alerte. Toute fenêtre demandée par le pipeline doit contenir des données : une réponse vide fait donc échouer le lot.
- **Un échec arrête la commande.** En cas d'erreur, le lot passe au statut `echec` avec le message de l'erreur, puis l'erreur est relancée. La commande s'arrête alors avec le code de sortie 1, qu'un orchestrateur peut détecter. Relancer la même commande est sans danger grâce à l'upsert : les mois déjà chargés ne sont pas modifiés. Un lot resté `en_cours` signale une exécution interrompue (Ctrl+C, arrêt de la machine).
- **Connexion à `127.0.0.1` plutôt qu'à `localhost`.** Sur le poste de développement, `localhost` tente d'abord l'adresse IPv6 `::1`, alors que le port de PostgreSQL n'est publié que sur `127.0.0.1`. Chaque connexion attendait environ 8 s, contre 0,03 s avec l'adresse explicite.

### Validation

**Tests automatisés : 30 tests pytest.**

| Type | Fichiers | Ce qui est vérifié |
|---|---|---|
| Unitaires (20) | `test_extract.py`, `test_api_client.py`, `test_pipeline.py` | Découpage des fenêtres (changement d'année, changement d'heure), recul de N mois, paramètres d'export, nouvelles tentatives et abandon, lecture de la dernière date publiée, choix des N derniers mois en heure de Paris, lecture de la ligne de commande. Une fausse API remplace le réseau. |
| Intégration (10) | `test_load.py`, `test_pipeline.py` | Insertion, rechargement sans changement, détection d'une correction, annulation d'un lot en erreur, tenue du carnet en succès et en échec, fenêtre vide. Ces tests utilisent la vraie base PostgreSQL : chacun s'exécute dans une transaction annulée à la fin, sans laisser de trace. |

Les tests d'intégration nécessitent que le conteneur PostgreSQL soit démarré. Chaque garde-fou important a été volontairement saboté pour vérifier que son test échoue.

**Chargement initial du 17/11/2026.**

| Jeu | Période | Lots | Lignes | Durée |
|---|---|---|---|---|
| `eco2mix-national-cons-def` | 2021-11 à 2026-08 | 58, tous en succès | 169 440 | 4 min 43 s |
| `eco2mix-national-tr` | 2026-09 à 2026-11 | 3, tous en succès | 7 584 | 12 s |

Contrôles réalisés après le chargement :

- **Volumes.** Un mois complet compte 96 quarts d'heure par jour, y compris lors des changements d'heure : en mars, les 4 lignes fantômes compensent l'heure qui n'existe pas ; en octobre, la source omet 4 quarts d'heure de l'heure qui se répète. Tous les mois respectent cette règle, sauf novembre 2026 pour `tr`, mois en cours (1 728 lignes sur 2 880).
- **Couverture.** `cons-def` couvre la période du 01/11/2021 au 31/08/2026, et `tr` celle du 01/09/2026 au lendemain du chargement (prévisions J+1). Les deux jeux se raccordent sans trou.
- **Idempotence.** Le rechargement de mars 2025 a reçu 2 976 lignes, sans en insérer ni en modifier aucune.
- **Détection des changements.** Lors d'un essai préalable, deux chargements de `tr` espacés d'environ dix minutes ont détecté 24 lignes corrigées par la source. Cela confirme l'intérêt de relire régulièrement les données récentes (proposition P3 de l'étude de l'API).

## Transformation (dbt)

### Rôle

Le projet dbt du dossier `dbt/energy_warehouse` construit les couches staging et analytics à partir de RAW. Les transformations sont écrites en SQL et s'exécutent à l'intérieur de PostgreSQL. Une seule commande construit tous les modèles et exécute tous les tests, dans l'ordre de leurs dépendances :

```bash
cd dbt/energy_warehouse
dbt build
```

dbt utilise les mêmes variables `POSTGRES_*` que le code Python. En local, il lit lui-même le fichier `.env`. Le fichier `profiles.yml` est versionné, car il ne contient que des références à ces variables, jamais leurs valeurs. Les versions sont figées dans `dbt/requirements.txt` : dbt-core 1.12.7 et dbt-postgres 1.11.0. dbt 2 ne prend pas encore PostgreSQL en charge.

### Modèles

| Modèle | Schéma et forme | Une ligne représente |
|---|---|---|
| `stg_eco2mix` | `staging`, vue | une ligne de `raw.eco2mix_national`, avec ses mesures typées |
| `stg_eco2mix_instants` | `staging`, vue | un instant (`date_heure`) dans sa version la plus fiable, hors lignes fantômes |
| `fct_consommation` | `analytics`, table | un instant où la consommation est mesurée |
| `fct_production` | `analytics`, table | un instant mesuré et une filière de production |
| `dim_filiere` | `analytics`, table chargée depuis un fichier CSV (seed) | une filière de production |
| `dim_date` | `analytics`, table | un jour du calendrier |

Les tables de faits se relient aux dimensions par la colonne `date` (vers `dim_date`) et par la colonne `filiere` (vers `dim_filiere`). C'est un schéma en étoile, la forme attendue par Power BI.

### Décisions

- **Vues en staging, tables en analytics.** Une vue ne stocke rien et reflète toujours le contenu de RAW. Les tables analytics sont calculées à chaque `dbt build`, puis lues rapidement par Power BI. Par défaut, dbt aurait nommé le schéma analytics `staging_analytics`, en ajoutant au schéma du profil celui demandé par le modèle. La macro `macros/generate_schema_name.sql` utilise le nom demandé tel quel, pour retrouver les trois schémas de l'entrepôt.
- **Reconstruction complète, mesurée.** Chaque `dbt build` reconstruit les tables analytics en entier, historique compris. Le 20/12/2026, dans l'environnement de test, un modèle incrémental, qui ne traite que les données récentes, a été essayé sur `fct_production`. Les durées y varient beaucoup d'un essai à l'autre : de 3 à 27 s pour reconstruire la table (738 800 lignes), de 1 à 23 s pour une fusion (`merge`) des 7 derniers jours. Cette fusion ignore les révisions plus anciennes : le 17/12/2026, la relecture de `cons-def` a modifié 11 663 lignes de janvier à août 2026, et ajouté septembre et octobre consolidés. Rejouée, cette consolidation laisse septembre et octobre en temps réel. Une fenêtre de 120 jours la capte, mais garde les quarts d'heure temps réel à côté des demi-heures consolidées : des jours de 36 heures, que le test `assert_production_24_heures_au_plus` signale. Reconstruire chaque jour modifié dans RAW depuis trois jours (`delete+insert`) donne le même résultat que la reconstruction complète, mais prend 10,6 s le jour de la consolidation, et dépend des dates de chargement de RAW. Le gain, au mieux quelques secondes par jour, se perd dans ces écarts, et ne justifie pas ce risque. La décision sera revue si la reconstruction complète dépasse quelques minutes.
- **Fraîcheur lue sur la dernière mesure.** `dbt source freshness` compare l'instant de la dernière mesure temps réel de `raw.eco2mix_national` (la `date_heure` des lignes de `tr` dont la consommation est renseignée) à l'heure actuelle. Il avertit au-delà d'un jour, et signale une erreur au-delà de deux. Le DAG charge une fois par jour : entre deux chargements, la dernière mesure vieillit d'un peu plus de 24 heures. La date d'insertion (`insere_le`) aurait trompé : le 20/12/2026, le chargement de 6 h n'a inséré aucune ligne, car les lignes du jour, avec leurs prévisions, étaient arrivées la veille. Ses 161 mises à jour apportaient pourtant, entre autres, les mesures de la nuit. Les données consolidées, publiées une fois par mois, ne sont pas surveillées.
- **Conversion tolérante des mesures, stricte des horodatages.** Une mesure n'est convertie en `numeric` que si sa valeur est un nombre valide (`pg_input_is_valid`). Sinon, elle devient NULL (RG13). Sur cinq ans, une seule valeur est concernée (`"ND"`), mais une conversion directe faisait échouer tout le modèle. À l'inverse, `date_heure` est convertie sans tolérance : un horodatage invalide doit arrêter la construction (RG01). La liste des 36 mesures est écrite une seule fois, et une boucle Jinja génère leurs conversions.
- **Une ligne par instant.** Une ligne est « fantôme » quand sa date et son heure locales ne correspondent pas à sa `date_heure` convertie en heure de Paris (RG09). Les 20 lignes concernées sont marquées dans `stg_eco2mix` (`est_fantome`), qui reste fidèle à RAW, puis exclues de `stg_eco2mix_instants`. Quand un instant existe en plusieurs versions, ce modèle garde la plus fiable : définitive, puis consolidée, puis temps réel. Cette règle sert depuis le 17/12/2026 : ce matin-là, la relecture quotidienne de `cons-def` a chargé septembre et octobre 2026 consolidés, déjà présents dans RAW en temps réel. Pour ces deux mois, staging retient désormais la version consolidée. La nature retenue reste visible dans les tables de faits (RG07), et `date_heure` y est unique (RG04).
- **Énergie = puissance × durée.** La source publie des puissances moyennes, en MW. Les données consolidées et définitives sont mesurées toutes les demi-heures, et les données temps réel tous les quarts d'heure. La durée d'un intervalle (`duree_h`) vaut donc 0,5 h ou 0,25 h. Cette règle est définie à un seul endroit, `stg_eco2mix_instants`, et les deux tables de faits la réutilisent. Les instants sans mesure ne sont pas comptés comme des zéros : ils sont écartés des tables de faits (RG05). Ce sont les quarts d'heure intermédiaires de `cons-def` et les instants futurs de `tr`, qui ne portent que des prévisions (RG15). Les unités figurent dans le nom des colonnes : `consommation_mw`, `consommation_mwh`, `taux_co2_g_par_kwh` (RG11).
- **Deux tables de faits, dont la production au format long.** Le cahier des charges envisageait une table de faits unique (§10.4). Or la consommation (une ligne par instant) et la production (une ligne par instant et par filière) n'ont pas le même grain. Dans une table commune, la consommation serait répétée sur chaque ligne de filière, et une somme la compterait huit fois. `fct_production` contient une ligne par filière plutôt qu'une colonne par filière, comme le recommandait le cahier des charges. Power BI peut ainsi ventiler la production par filière ou par catégorie avec une seule mesure. Les 8 filières principales sont retenues. Leur détail (éolien terrestre et en mer, types de centrales à gaz, etc.) reste disponible en staging.
- **Filières décrites dans un seed.** `dim_filiere` est appelée `dim_energy_source` dans le cahier des charges. C'est un fichier CSV versionné, car le classement des filières est une convention qui doit être écrite et relue. Il suit celui de RTE, qui compte comme renouvelables l'hydraulique, y compris le turbinage des STEP, et les bioénergies, y compris l'incinération des déchets. Le nucléaire est classé bas carbone, mais non renouvelable.
- **Calendrier en années complètes.** `dim_date` va du 1er janvier de la première année de données au 31 décembre de la dernière. Ses bornes sont lues dans les données, et elle s'étend d'elle-même quand une nouvelle année est chargée. Elle respecte les quatre règles d'une table de dates Power BI : dates uniques, non vides, sans trou et en années complètes. Les noms des mois et des jours viennent de listes écrites dans le modèle, et non de `to_char`, qui écrit dans la langue du serveur (ici l'anglais). Les saisons sont météorologiques : décembre à février pour l'hiver, et ainsi de suite. La dimension `dim_time` envisagée par le cahier des charges n'a pas été créée : l'heure locale est une colonne des tables de faits.

### Validation

**Tests automatisés : 19 tests dbt**, exécutés par `dbt build` après chaque modèle.

| Test | Modèles | Ce qui est garanti |
|---|---|---|
| `unique`, `not_null` sur `date_heure` | `stg_eco2mix_instants`, `fct_consommation` | Un seul enregistrement par instant (RG04). |
| `not_null` sur `rang_nature` | `stg_eco2mix` | Toutes les natures reçues sont connues. Une nature nouvelle ou mal orthographiée est signalée. |
| `not_null` sur `consommation_mwh` et `production_mwh` | tables de faits | Chaque ligne de fait porte son énergie. |
| `not_null` sur `tranche_horaire` | `fct_consommation` | Chaque instant appartient à une tranche d'une heure, utilisée par le profil horaire de Power BI. |
| `unique`, `not_null` sur les clés | `dim_date`, `dim_filiere` | Une jointure vers une dimension ne duplique aucun fait. |
| `relationships` sur `date` et `filiere`, `not_null` sur `filiere` | tables de faits | Chaque fait trouve sa date et sa filière : aucune ligne orpheline dans Power BI. `relationships` ignore les valeurs vides, d'où le `not_null`. |
| `assert_jours_de_24_heures_au_plus` | `fct_consommation` | Aucun jour ne cumule plus de 24 h de mesures : la durée des intervalles est juste. |
| `assert_production_24_heures_au_plus` | `fct_production` | Aucune filière ne cumule plus de 24 h de mesures par jour : aucune heure n'est comptée deux fois. |
| `assert_dim_date_continue` | `dim_date` | Le calendrier est sans trou et couvre des années complètes. |

Chaque test a été volontairement saboté pour vérifier qu'il échoue. Cette pratique a révélé un test de `dim_filiere` qui visait une colonne inexistante portant le nom de la table. PostgreSQL lisait ce nom comme la ligne entière, et le test réussissait sans rien vérifier. Il a été corrigé.

**Fraîcheur.** Essais du 20/12/2026, dans l'environnement de test : `dbt source freshness` affiche `PASS`. Avec un seuil d'avertissement abaissé à une heure, il affiche `WARN` et se termine avec le code de sortie 0. Avec un seuil d'erreur abaissé à 12 heures, il affiche `ERROR STALE` et se termine avec le code 1.

**Volumes au 20/11/2026.**

| Modèle | Lignes |
|---|---|
| `stg_eco2mix` | 177 024, autant que RAW |
| `stg_eco2mix_instants` | 177 004, après exclusion des 20 lignes fantômes |
| `fct_consommation` | 92 195 |
| `fct_production` | 737 560, soit 92 195 instants × 8 filières |
| `dim_filiere` | 8 |
| `dim_date` | 2 191, de 2021 à 2026 |

Contrôles de vraisemblance :

- **Consommation annuelle.** 450,1 TWh en 2022, 435,5 en 2023, 440,0 en 2024 et 443,8 en 2025.
- **Production 2024 par catégorie.** Nucléaire 361,7 TWh, renouvelable 156,8 TWh et fossile 19,2 TWh, des valeurs cohérentes avec le bilan électrique 2024 publié par RTE.
- **Solde.** En 2022, la production (443,3 TWh) est inférieure à la consommation : c'est l'année où une grande partie du parc nucléaire était à l'arrêt, et où la France a importé de l'électricité. Les années suivantes, la production dépasse nettement la consommation, et la France exporte.
- **Durée mesurée par jour.** 24 h, sauf au passage à l'heure d'été (23 h) et pour les jours incomplets à la source.
- **Saisonnalité.** En 2024, la puissance moyenne consommée atteint 61 610 MW en hiver, contre 42 647 MW en été : la consommation française dépend fortement de la température, à cause du chauffage électrique. Elle baisse aussi le week-end : 45 746 MW en moyenne le dimanche, contre 52 080 MW le mardi.

### Limites

- **Trace des valeurs non convertibles.** RG13 demande que les valeurs converties en NULL soient tracées. Elles ne sont pas encore comptées ni signalées.
- **Prévisions futures.** Les tables de faits ne contiennent que des instants mesurés. Les prévisions des instants à venir, publiées dans `tr`, ne sont pas encore exposées en analytics (RG10).
- **Mesures restées en staging.** Les échanges commerciaux (RG14), le stockage (pompage, batteries) et le détail des filières ne sont pas encore repris en analytics.

## Orchestration (Airflow)

### Rôle

Airflow lance chaque jour, à 6 h (heure de Paris), le chargement des mois récents dans RAW, puis la construction de l'entrepôt par dbt. Il ne calcule rien lui-même. Il exécute les commandes décrites dans les sections précédentes, dans le bon ordre. Il réessaie en cas d'échec, signale les échecs définitifs et conserve l'historique des exécutions (§11).

Toute la plateforme démarre avec Docker Compose :

```bash
docker compose up -d
```

Au premier lancement, Docker construit l'image Airflow, ce qui prend environ 4 min 30. L'interface est ensuite accessible à l'adresse `http://127.0.0.1:8080`, avec le compte défini par `AIRFLOW_ADMIN_USER` et `AIRFLOW_ADMIN_PASSWORD` dans `.env`. La commande `docker compose down -v` supprime les volumes, c'est-à-dire les données de l'entrepôt et l'historique d'Airflow. Elle ne doit être utilisée que pour une réinitialisation volontaire.

### Services

| Service | Rôle |
|---|---|
| `postgres` | L'entrepôt (RAW, staging, analytics), publié sur `127.0.0.1:5433`. |
| `airflow-db` | La base interne d'Airflow : exécutions, états des tâches, comptes. Elle n'est pas publiée hors de Docker. |
| `airflow-init` | Service ponctuel. Il prépare la base d'Airflow et crée le compte administrateur, puis s'arrête. Les autres services Airflow attendent qu'il ait réussi. |
| `airflow-apiserver` | L'interface web et l'API, publiées sur `127.0.0.1:8080`. |
| `airflow-scheduler` | Décide quand lancer chaque tâche et l'exécute (`LocalExecutor`). |
| `airflow-dag-processor` | Lit les fichiers du dossier `airflow/dags` et les transmet au scheduler. |

Les trois services Airflow utilisent la même image, `energy-airflow:3.4.0`, décrite par `airflow/Dockerfile`. Elle part de l'image officielle `apache/airflow:3.4.0-python3.11` et ajoute deux environnements virtuels : `/opt/venvs/ingestion` pour le code Python, et `/opt/venvs/dbt` pour dbt. Leurs bibliothèques sont installées à partir des mêmes fichiers `requirements.txt` qu'en local. Les dossiers `ingestion` et `dbt` ne sont pas copiés dans l'image : ils sont montés en lecture seule.

### DAG

| DAG | Planning | Tâches |
|---|---|---|
| `energy_data_pipeline` | Chaque jour à 6 h, heure de Paris | `load_raw_tr` et `load_raw_cons_def` en parallèle, puis `dbt_build`, puis `dbt_source_freshness` |
| `check_environment` | Manuel | `versions`, puis `connexion_entrepot` (`dbt debug`) |

Les tâches de `energy_data_pipeline` exécutent les commandes suivantes :

| Tâche | Commande | Mois relus |
|---|---|---|
| `load_raw_tr` | `pipeline.py eco2mix-national-tr` suivi du mois précédent et du mois en cours | 2 |
| `load_raw_cons_def` | `pipeline.py eco2mix-national-cons-def --recent 12` | les 12 derniers mois publiés |
| `dbt_build` | `dbt build` | – |
| `dbt_source_freshness` | `dbt source freshness` | – |

`check_environment` sert au diagnostic. Il affiche les versions installées dans l'image et vérifie que dbt joint l'entrepôt.

### Décisions

- **Airflow orchestre, le code existant travaille.** Chaque tâche est une commande Bash (`BashOperator`), celle qu'on lancerait à la main, et son code de sortie décide de son succès. Le cahier des charges envisageait six tâches (§11). Le DAG n'en compte que quatre :
  - extraction, contrôle et chargement d'un mois forment un seul lot dans `pipeline.py` (un lot = une transaction). Les séparer obligerait à stocker les données entre deux tâches ;
  - `dbt build` construit staging et analytics et exécute les tests dans l'ordre de leurs dépendances. Il n'exécute pas les modèles situés après un test en échec. Trois tâches dbt referaient ce travail à la main ;
  - la quatrième, `dbt_source_freshness`, ne transforme rien : elle contrôle la fraîcheur des données.
- **Images et environnements séparés.** dbt, le code d'ingestion et Airflow dépendent de bibliothèques communes, dans des versions parfois incompatibles. Chaque outil a donc son propre environnement virtuel dans l'image. Les versions sont figées : `apache/airflow:3.4.0-python3.11`, `postgres:18.7` et les fichiers `requirements.txt`.
- **Code monté en lecture seule.** Une modification du code ou d'un modèle est prise en compte à l'exécution suivante, sans reconstruire l'image. Airflow ne peut pas modifier le projet. Comme le dossier `dbt` est en lecture seule, les journaux et fichiers compilés de dbt sont écrits dans `/tmp` (`DBT_LOG_PATH`, `DBT_TARGET_PATH`).
- **L'entrepôt joint par le nom du service.** Dans un conteneur, `127.0.0.1` désigne le conteneur lui-même, et non le poste. Les tâches joignent donc l'entrepôt à l'adresse `postgres:5432` : le nom du service dans Docker Compose et le port interne. Seul le poste utilise `127.0.0.1:5433`. Ces valeurs sont fournies aux conteneurs par Docker Compose, à la place de celles du fichier `.env`.
- **Secrets hors du dépôt.** Les mots de passe des deux bases, le compte administrateur et la clé de signature partagée par les composants d'Airflow (`AIRFLOW_JWT_SECRET`) viennent de `.env`, qui n'est pas versionné. Les ports ne sont publiés que sur `127.0.0.1` : ils ne sont pas accessibles depuis le réseau.
- **Mois relus chaque jour.** Pour `tr`, le DAG relit le mois précédent et le mois en cours, en heure de Paris, pour capter les corrections de la source (RG08). Ces mois sont calculés à partir de `run_after`, la date de demande de l'exécution, car les exécutions lancées en ligne de commande n'ont pas de `logical_date`. Pour `cons-def`, il relit les 12 mois qui se terminent à la dernière date publiée, et non à la date du jour. Les mois récents ne sont pas encore publiés en consolidé : les demander ferait échouer le garde-fou des fenêtres vides. Le jour où RTE publie un nouveau mois consolidé, la période avance d'elle-même, et staging préfère cette version au temps réel. C'est la fenêtre de réconciliation proposée par le cahier des charges (§11.1), sauf pour `tr` (voir les limites).
- **Planning en heure de Paris, sans rattrapage.** Le planning `CronTriggerTimetable("0 6 * * *", timezone="Europe/Paris")` lance le DAG à 6 h locales, avant le début de la journée, y compris après les changements d'heure. Avec `catchup=False`, une exécution manquée (poste éteint) est lancée au démarrage suivant, et les jours manqués ne sont pas rattrapés. Si l'arrêt n'a couvert qu'un matin, une seule exécution part. Après un arrêt de plusieurs jours, il peut en partir deux : la première exécution manquée, puis la plus récente, selon que le scheduler ou le dag-processor reprend le premier (voir le réveil du 14/12/2026). Rattraper chaque jour manqué ne servirait à rien : chaque exécution relit des mois entiers, et la dernière suffit à remettre RAW à jour, tant que l'arrêt ne dépasse pas un mois.
- **Une exécution à la fois.** Avec `max_active_runs=1`, Airflow ne laisse tourner qu'une exécution du DAG. Une exécution déclenchée pendant une autre attend sa fin, à l'état `queued`. Au réveil, la seconde exécution n'est créée qu'à la fin de la première. Deux exécutions simultanées ne mettraient pas les données en danger, grâce à l'upsert idempotent. Mais leurs `dbt build` construiraient les mêmes modèles au même moment : ils se ralentiraient, et l'un pourrait échouer sur une vue que l'autre est en train de créer.
- **Réessayer avant d'alerter.** Une tâche en échec est relancée deux fois, à 5 minutes d'intervalle, sauf `dbt_source_freshness` (voir « Fraîcheur vérifiée après la construction »). Beaucoup de pannes sont passagères : le 17/11/2026, l'API a renvoyé des mois vides pendant moins d'une minute. Relancer est sans danger grâce à l'upsert idempotent (CA08). Après la dernière tentative, la fonction `alerter` écrit une ligne `ALERTE` dans le journal de la tâche.
- **Pas de transformation sur un chargement incomplet.** `dbt_build` ne démarre que si les deux chargements ont réussi. Sinon, il passe à l'état `upstream_failed`, et les tables analytics gardent leur dernier état cohérent. Une exécution en échec se répare avec **Clear** : ses tâches repartent dans la même exécution, et l'historique montre que l'incident a été réparé.
- **Fraîcheur vérifiée après la construction.** `dbt_source_freshness` s'exécute après `dbt_build`. En parallèle, les deux commandes dbt écriraient en même temps dans le même dossier `target`. Placée avant, une erreur de fraîcheur empêcherait la construction, alors que les données consolidées peuvent avoir changé. Une erreur fait échouer la tâche, et `alerter` écrit sa ligne `ALERTE` ; un avertissement n'apparaît que dans le journal de la tâche. Elle n'a aucune reprise (`retries=0`) : relancer la vérification cinq minutes plus tard ne rendrait pas les données plus fraîches.
- **Redémarrage automatique.** Les services permanents ont la politique `restart: unless-stopped`, et Docker Desktop démarre à l'ouverture de la session Windows. La plateforme repart donc seule après un redémarrage du poste. `airflow-init` n'a pas cette politique : il se relancerait en boucle après chaque fin normale.
- **Journalisation (§12.3).** Le carnet `raw.lots_ingestion` enregistre, pour chaque lot, la période, les lignes reçues, insérées et modifiées, ainsi que l'erreur éventuelle. Airflow conserve les journaux de chaque tentative, avec leurs dates et leurs durées, dans le volume `airflow_logs`.

### Validation

Essais réalisés le 22/11/2026 :

| Essai | Résultat |
|---|---|
| Adresse de l'entrepôt remplacée par `127.0.0.1` | `dbt debug` échoue (`Connection refused`). L'adresse `postgres` est donc nécessaire. |
| Entrepôt arrêté pendant une exécution | 3 tentatives à 5 minutes d'intervalle, puis échec, ligne `ALERTE` dans le journal, et `dbt_build` en `upstream_failed`. Après le redémarrage de l'entrepôt, la relance réussit, et seules les lignes corrigées entre-temps par la source sont modifiées. |
| Planning appliqué après 6 h | L'exécution du jour est lancée aussitôt, à 20 h 41, et réussit. |
| Redémarrage de Docker Desktop | Tous les services repartent seuls. |
| Exécution complète | 14 lots en succès en 44 s. Pour `cons-def` (28 s), 12 mois de 2025-09 à 2026-08, sans ligne insérée ni modifiée. Pour `tr` (6 s), 2 mois, dont 14 lignes corrigées par la source en novembre. Puis `dbt build` (14 s) : `PASS=23`. Les numéros des lots des deux jeux s'entremêlent : les chargements ont bien tourné en parallèle. |

**Incident du 22/11/2026.** Lors de l'ajout de l'option `--recent`, la déclaration de l'argument `dataset` a été supprimée par erreur. Les 28 tests passaient, car aucun ne vérifiait la ligne de commande. Le soir même, deux exécutions ont échoué : la commande refusait ses arguments (code de sortie 2) à chacune des 3 tentatives, et `dbt_build` n'a pas démarré. Aucun lot n'a été ouvert, et RAW n'a pas été touché. Deux tests de la ligne de commande ont d'abord été écrits et vus en échec, avec le même message qu'Airflow. L'argument a ensuite été rétabli. La dernière exécution a été réparée avec **Clear**.

**Fonctionnement du 22/11 au 01/12/2026.** Les 10 exécutions planifiées ont réussi. Quatre ont démarré en retard, car le poste était éteint ou en veille à 6 h : chacune a été lancée une seule fois, au démarrage suivant. Le 24/11, le poste s'est remis en veille pendant l'exécution, pendant plus de quatre heures. À son réveil, Airflow a déclaré les premières tentatives en échec, faute de signe de vie, puis la nouvelle tentative a réussi, sans alerte.

**Réveil du 14/12/2026.** Le 11/12, le poste était éteint à 6 h, et l'exécution du jour a démarré à 18 h 10. La plateforme est ensuite restée arrêtée jusqu'au 14/12 à 16 h 24. À cette minute, Airflow a créé deux exécutions, à 0,3 s d'écart : `scheduled__2026-12-12`, la première manquée, et `scheduled__2026-12-14`, la plus récente. Le 13 a été sauté. Les deux ont tourné en même temps et réussi, mais leurs `dbt build` se sont chevauchés et ont duré 91 et 67 s, alors qu'une reconstruction dure d'habitude 11 à 25 s. Dans un environnement de test, le même scénario, le 19/12, a fait échouer une première tentative de `dbt_build` (`relation "stg_eco2mix_instants" already exists`), rattrapée par la relance. Depuis, le DAG n'autorise qu'une exécution à la fois (`max_active_runs=1`). Essais du 20/12/2026, dans l'environnement de test : deux exécutions déclenchées coup sur coup se sont enchaînées, la seconde restant en `queued` jusqu'à la fin de la première ; après un arrêt de quatre minutes d'un DAG d'essai planifié chaque minute, Airflow a lancé la première exécution manquée, puis la plus récente, créée seulement à la fin de la première.

**Fraîcheur dans le DAG.** Essais du 20/12/2026, dans l'environnement de test : une exécution complète se termine par `dbt_source_freshness` en succès (`PASS`). Avec des seuils abaissés à une et deux minutes, `dbt_build` réussit, puis `dbt_source_freshness` échoue dès sa première tentative (`ERROR STALE`, code de sortie 1), et son journal contient la ligne `ALERTE`.

### Limites

- **Alerte limitée au journal.** Un échec définitif s'affiche en rouge dans l'interface et écrit une ligne `ALERTE` dans le journal, mais aucune notification n'est envoyée (courriel, messagerie).
- **Relecture partielle de `tr`.** Le cahier des charges proposait de relire chaque jour tout le jeu temps réel (§11.1). Le DAG n'en relit que le mois précédent et le mois en cours. Le 22/11/2026, `tr` couvrait du 01/09 au 23/11 (prévisions du lendemain comprises) : septembre n'était donc plus relu. Ses éventuelles corrections ont été remplacées par la version consolidée le 17/12/2026, quand `cons-def` a couvert ce mois. Une amélioration possible serait de relire `tr` de sa première à sa dernière date publiée, sur le modèle de `--recent`.
- **Mois précédent publié en consolidé.** Un mois consolidé quitte le jeu temps réel de l'API : le 20/12/2026, `cons-def` s'arrêtait au 31/10 et `tr` commençait le 01/11. Si RTE publiait un jour le mois précédent en consolidé avant la fin du mois en cours, `load_raw_tr` demanderait un mois absent de `tr`. Le garde-fou des fenêtres vides le ferait échouer chaque matin jusqu'à la fin du mois, et l'entrepôt ne serait plus reconstruit. La relecture de `tr` de sa première à sa dernière date publiée lèverait aussi cette limite.
- **Exécution locale.** Le pipeline ne tourne que lorsque le poste et Docker Desktop sont allumés.
- **Fraîcheur vérifiée par le DAG.** Un DAG en pause ou un poste éteint ne lance pas la vérification : `dbt source freshness` se lance aussi à la main (README, « Surveiller »). Un avertissement ne fait pas échouer la tâche : il ne se lit que dans son journal. Et la vérification suit le chargement : une source figée depuis la veille ne donne d'abord qu'un avertissement, l'erreur vient le lendemain.
- **DAG non couverts par pytest.** Une erreur dans un fichier de DAG n'apparaît que dans l'interface d'Airflow. Un test d'import des DAG demanderait d'installer Airflow dans l'environnement de test.
- **Contrat de données.** Le contrôle des données reçues se limite aux garde-fous du chargement (fenêtre vide, clé typée). Un champ renommé par la source ne ferait pas échouer le pipeline : la mesure correspondante deviendrait vide en staging (risque « évolution du schéma API », §16).

## Restitution (Power BI)

### Rôle

Le rapport `powerbi/energy_dashboard.pbip` présente les indicateurs du cahier des charges (§9 et §14) à partir des quatre tables du schéma `analytics`. Il ne lit ni RAW ni staging. Il s'ouvre avec Power BI Desktop, sous Windows.

Le rapport est enregistré au format PBIP. Le modèle (`energy_dashboard.SemanticModel`, au format TMDL) et les pages (`energy_dashboard.Report`, au format PBIR) sont des fichiers texte, que Git compare ligne à ligne. Les données importées (`.pbi/cache.abf`) et les réglages locaux (`.pbi/localSettings.json`) ne sont pas versionnés. Après un clonage, le rapport s'ouvre donc sans données : **Accueil > Actualiser** les charge depuis l'entrepôt, qui doit être démarré. À la première connexion, Power BI demande le compte de l'entrepôt (`POSTGRES_USER` et `POSTGRES_PASSWORD` dans `.env`), puis l'accord pour une connexion non chiffrée. Il conserve ces identifiants sur le poste, jamais dans les fichiers du rapport.

### Modèle

| Table | Contenu | Relations |
|---|---|---|
| `fct_consommation` | Faits : un instant où la consommation est mesurée | `date` vers `dim_date` |
| `fct_production` | Faits : un instant mesuré et une filière | `date` vers `dim_date`, `filiere` vers `dim_filiere` |
| `dim_date` | Calendrier, marqué comme table de dates | – |
| `dim_filiere` | Filières de production | – |

Les trois relations sont de type plusieurs-à-un, avec un filtrage à sens unique : un filtre posé sur une dimension s'applique aux faits, jamais l'inverse. Les deux tables de faits ne sont pas reliées entre elles : un filtre sur la filière n'atteint pas `fct_consommation`.

### Mesures

Toutes les valeurs du rapport viennent de 13 mesures DAX, rangées dans la table de faits qu'elles lisent.

| Mesure | Calcul |
|---|---|
| `Énergie consommée (TWh)` | Somme de `consommation_mwh`, divisée par 1 000 000. |
| `Durée mesurée (h)` | Somme de `duree_h`. |
| `Puissance moyenne (MW)` | Énergie consommée, en MWh, divisée par la durée mesurée. |
| `Puissance maximale (MW)`, `Puissance minimale (MW)` | Plus grande et plus petite valeur de `consommation_mw`. |
| `Intensité carbone (g/kWh)` | Moyenne de `taux_co2_g_par_kwh`, pondérée par la durée. |
| `Prévision J-1 (MW)` | Moyenne de `prevision_j1_mw`, pondérée par la durée. |
| `Écart absolu J-1 (MW)` | Moyenne, pondérée par la durée, de l'écart en valeur absolue entre la prévision J-1 et la consommation. |
| `Écart relatif J-1` | Écart absolu divisé par la puissance moyenne. |
| `Production (TWh)` | Somme de `production_mwh`, divisée par 1 000 000. |
| `Production toutes filières (TWh)` | Production, sans tenir compte des filtres posés sur `dim_filiere`. |
| `Part du nucléaire` | Production de la filière `nucleaire`, divisée par la production toutes filières. |
| `Part des renouvelables` | Production des filières renouvelables (`est_renouvelable`), divisée par la production toutes filières. |

### Pages

| Page | Visuels | Analyses (§9.1) |
|---|---|---|
| Consommation | Segments de l'année et de la saison. Carte : énergie consommée, puissances moyenne, maximale et minimale. Puissance moyenne par jour. Énergie consommée par mois. Puissance moyenne par jour de la semaine et par tranche horaire, en carte de chaleur. | 1 et 2 |
| Production et carbone | Segment de l'année. Carte : production, parts du nucléaire et des renouvelables, intensité carbone. Production par filière. Intensité carbone par jour. | 3, 4 et 6 |
| Prévision | Segment de la nature des données, en sélection unique et réglé sur le temps réel. Segment de l'année. Carte : écarts absolu et relatif. Puissance réalisée et prévision J-1 par jour. | 5 |
| Contrôles | Trois matrices des indicateurs par année. Page masquée, réservée à la vérification. | – |

### Décisions

- **Mode Import.** Power BI copie les tables analytics, soit plus de 800 000 lignes de faits, dans son modèle en mémoire. Les visuels réagissent sans interroger PostgreSQL, et le rapport reste consultable quand l'entrepôt est arrêté. En contrepartie, il montre les données de la dernière actualisation (voir les limites). Le mode DirectQuery, lui, interrogerait l'entrepôt à chaque clic.
- **Aucune transformation dans Power BI.** Power Query se contente de lire les quatre tables et de leur donner un nom court. Une colonne utile au rapport est ajoutée dans dbt, comme la tranche horaire (`tranche_horaire`, de 0 à 23) créée pour la carte de chaleur. Elle est ainsi définie à un seul endroit, testée par dbt, et identique pour tout outil qui lit l'entrepôt.
- **Relations et calendrier maîtrisés.** La détection automatique des relations et l'option « Date/heure automatique » sont désactivées. La première peut créer des relations fausses. La seconde crée une table de dates cachée pour chaque colonne de date, en double de `dim_date`. Les trois relations sont donc créées à la main, et `dim_date` est marquée comme table de dates. Les noms des mois et des jours sont triés par leur numéro (`mois`, `jour_semaine`), et non par ordre alphabétique.
- **Uniquement des mesures explicites.** Les colonnes numériques des faits sont masquées. Les colonnes numériques qui servent de catégories (`annee`, `mois`, `tranche_horaire`, etc.) ne sont jamais additionnées. Enfin, l'option « Décourager les mesures implicites » empêche de glisser une colonne dans les valeurs d'un visuel. Chaque nombre affiché vient ainsi d'une mesure documentée. Cette protection a été ajoutée après une erreur (voir la validation).
- **Moyennes pondérées par la durée.** Une ligne représente une demi-heure (données consolidées et définitives) ou un quart d'heure (temps réel). Une moyenne simple donnerait autant de poids à un quart d'heure qu'à une demi-heure. La puissance moyenne est donc l'énergie divisée par la durée, et les autres moyennes sont pondérées par `duree_h`. L'erreur ne se verrait que sur une année qui mêle les deux durées. Au 01/12/2026, une moyenne simple donnerait 49 536 MW pour 2026, au lieu de 49 947 MW. Avant 2026, toutes les lignes durent une demi-heure, et les deux calculs coïncident.
- **Parts calculées sur toutes les filières.** Le dénominateur des parts retire tout filtre posé sur `dim_filiere` (`REMOVEFILTERS`). Les parts restent donc des parts de la production totale quand l'utilisateur sélectionne une filière ou une catégorie. Sans cette précaution, le dénominateur ne compterait que les filières sélectionnées : avec la seule catégorie « Renouvelable », le rapport afficherait 100 % de renouvelables et 230,7 % de nucléaire.
- **Intensité carbone publiée par la source.** L'intensité carbone est le `taux_co2` publié par RTE pour chaque instant, et non un calcul à partir de la production. Elle se trouve dans `fct_consommation`, qui n'est pas reliée à `dim_filiere` : sélectionner une filière ne la modifie pas. C'est voulu, car elle décrit l'ensemble du système électrique à cet instant.
- **Prévision comparée au temps réel.** RTE établit la prévision J-1 la veille, en s'appuyant sur les données temps réel. Les données consolidées et définitives sont recalculées plus tard, et elles dépassent la prévision d'environ 2 % en moyenne (voir la validation). Comparer la prévision à ces données mêlerait l'erreur de prévision et la correction de consolidation. L'observation « comparable » demandée au §9 est donc le temps réel. La page Prévision s'ouvre sur cette nature, et son segment n'en autorise qu'une à la fois.
- **Connexion locale non chiffrée.** Power BI joint l'entrepôt à l'adresse `127.0.0.1:5433`, comme le code Python. L'entrepôt n'active pas le chiffrement SSL : Power BI demande donc l'accord pour se connecter sans chiffrement. C'est acceptable ici, car le port n'est publié que sur `127.0.0.1` : les échanges ne quittent pas le poste.

### Validation

**Cohérence avec PostgreSQL (CA11).** La page Contrôles affiche les indicateurs par année. Ses valeurs sont identiques à celles calculées directement en SQL dans l'entrepôt :

| Année | Énergie consommée (TWh) | Puissance moyenne (MW) | Puissance maximale (MW) | Puissance minimale (MW) | Intensité carbone (g/kWh) | Production (TWh) | Part du nucléaire | Part des renouvelables |
|---|---|---|---|---|---|---|---|---|
| 2022 | 450,11 | 51 388 | 86 978 | 30 845 | 52,4 | 443,28 | 62,9 % | 26,3 % |
| 2023 | 435,53 | 49 723 | 83 757 | 29 798 | 29,7 | 492,52 | 65,0 % | 28,7 % |
| 2024 | 440,04 | 50 101 | 85 370 | 30 348 | 19,0 | 537,60 | 67,3 % | 29,2 % |
| 2025 | 443,83 | 50 671 | 87 713 | 30 311 | 17,3 | 545,79 | 68,3 % | 28,4 % |

**Lecture des pages**, sur l'année 2024 :

- **Production par filière.** Nucléaire 361,66 TWh, hydraulique 74,85, éolien 46,81, solaire 24,48, gaz 17,42, bioénergies 10,65, fioul 1,00 et charbon 0,72.
- **Sélection d'une filière.** Un clic sur la barre de l'éolien ramène la production à 46,81 TWh. Les parts (67,3 % et 29,2 %) et l'intensité carbone (19,0 g/kWh) ne changent pas.
- **Profil de consommation.** La carte de chaleur atteint son maximum le mardi de 12 h à 13 h (57 652 MW), et son minimum le dimanche de 5 h à 6 h (39 480 MW). En hiver, la consommation culmine à 19 h (69 391 MW le mardi), avec le chauffage et l'éclairage du soir. En été, elle culmine vers 13 h (51 085 MW). Dans les deux saisons, elle remonte à 23 h, quand les chauffe-eau se déclenchent en heures creuses.
- **Intensité carbone.** Selon les jours, elle varie de 7,4 g/kWh (13 mai) à 55,6 g/kWh (28 février). Les jours les plus élevés sont en hiver.

**Écart de prévision selon la nature des données**, au 01/12/2026 :

| Nature | Période | Prévision J-1 par rapport au réalisé | Écart absolu | Écart relatif |
|---|---|---|---|---|
| Temps réel | 09/2026 à 12/2026 | +0,29 % | 671 MW | 1,40 % |
| Consolidées | 01/2026 à 08/2026 | −2,32 % | 1 422 MW | 2,81 % |
| Définitives | 11/2021 à 12/2025 | −1,85 % | 1 241 MW | 2,43 % |

Face au temps réel, la prévision est presque sans biais. Face aux données consolidées et définitives, elle est environ 2 % trop basse. L'explication est une révision à la hausse de la consommation lors de la consolidation, vérifiée depuis.

**Révision de consolidation, au 20/12/2026.** Septembre et octobre 2026 sont présents dans RAW en deux versions : temps réel, puis consolidée. Sur les mêmes demi-heures, la consolidation relève la consommation de 2,02 % en septembre et de 1,57 % en octobre, alors que la prévision J-1 est identique dans les deux versions. La prévision dépasse ainsi le temps réel de 0,47 % et 0,35 %, mais reste inférieure au consolidé de 1,51 % et 1,21 %.

**Erreur corrigée.** Dans une première version, le graphique de l'intensité carbone recevait la colonne `annee` dans ses valeurs, au lieu de la date en axe. Power BI l'additionnait (« Somme de annee »), et le graphique n'avait pas d'axe des dates. La colonne a été remplacée par la date. Depuis, les colonnes numériques des dimensions ne sont plus résumées, et l'option « Décourager les mesures implicites » est activée.

### Limites

- **Actualisation manuelle.** Airflow met l'entrepôt à jour chaque matin, mais le rapport ne montre les nouvelles données qu'après un clic sur **Actualiser**. Une actualisation planifiée demanderait de publier le rapport sur le service Power BI et d'installer une passerelle de données locale.
- **Compte de l'entrepôt.** Power BI se connecte avec le compte principal de l'entrepôt, qui peut tout modifier. Un rôle en lecture seule sur le schéma `analytics` suffirait, selon le principe du moindre privilège.
- **Consultation locale.** Le rapport n'est pas publié : il se consulte sur le poste, avec Power BI Desktop, qui n'existe que sous Windows.
- **Granularité de l'évolution.** La consommation est présentée par jour et par mois. Le trimestre et l'intervalle de 15 ou 30 minutes ne sont pas représentés (§9.1, analyse 1).
