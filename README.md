# Energy Data Platform

[![CI](https://github.com/Gtoryo/energy-data-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/Gtoryo/energy-data-platform/actions/workflows/ci.yml)

Plateforme de données sur l'électricité en France. Chaque jour, elle collecte les données éCO2mix publiées par RTE, les conserve dans un entrepôt PostgreSQL, les transforme avec dbt et les présente dans un tableau de bord Power BI.

Le projet a été réalisé pour apprendre le métier de data engineer. Il couvre toute la chaîne : extraction depuis une API, chargement idempotent, modélisation en étoile, tests, orchestration, conteneurisation et restitution.

## Ce que fait la plateforme

- Elle conserve l'historique depuis novembre 2021 : consommation, production des 8 filières, intensité carbone et prévisions de consommation, toutes les 15 ou 30 minutes.
- Chaque matin à 6 h, elle relit les mois récents pour prendre en compte les corrections de la source, puis reconstruit l'entrepôt et exécute ses tests.
- Elle calcule les indicateurs du tableau de bord : énergie consommée, puissances moyenne, maximale et minimale, production par filière, parts du nucléaire et des renouvelables, intensité carbone et écart de prévision.

## Architecture

```text
API éCO2mix (RTE, portail ODRÉ)
    │  Python : extraction par mois, chargement idempotent
    ▼
raw         copie fidèle des réponses de l'API
    │  dbt : typage, dédoublonnage
    ▼
staging     une ligne par instant, dans sa version la plus fiable
    │  dbt : modèle en étoile, tests
    ▼
analytics   2 tables de faits et 2 dimensions
    │  Power BI, mode Import
    ▼
Tableau de bord : consommation, production et carbone, prévision
```

`raw`, `staging` et `analytics` sont les trois schémas de l'entrepôt PostgreSQL. Chaque jour, Airflow enchaîne le chargement puis dbt. Docker Compose démarre l'entrepôt et Airflow. Les choix de conception sont expliqués dans [docs/architecture.md](docs/architecture.md).

## Technologies

| Outil | Version | Rôle |
|---|---|---|
| Python | 3.11 | Extraction et chargement (`requests`, `psycopg`) |
| PostgreSQL | 18.7 | Entrepôt de données |
| dbt-core, dbt-postgres | 1.12.7, 1.11.0 | Transformation et tests des données |
| Apache Airflow | 3.4.0 | Orchestration |
| Docker Compose | – | Démarrage de l'entrepôt et d'Airflow |
| pytest, ruff | 9.2.0, 0.17.5 | Tests et contrôle du code Python |
| GitHub Actions | – | Intégration continue |
| Power BI Desktop | – | Tableau de bord |

## Organisation du dépôt

```text
.github/workflows/  intégration continue (GitHub Actions)
airflow/            image Airflow (Dockerfile), DAG et leurs tests
ci/                 échantillon de RAW et script des tests des DAG, pour la CI
database/init/      création de la couche RAW au premier démarrage
dbt/                projet dbt energy_warehouse
docs/               cahier des charges, étude de l'API, architecture, dictionnaire de données
exploration/        scripts d'étude de l'API, hors production
ingestion/          code Python (src) et tests (tests)
powerbi/            rapport Power BI, au format PBIP
docker-compose.yml  services de l'entrepôt et d'Airflow
```

## Installation

Le projet a été développé et testé sous Windows 11, avec Git Bash. Les commandes s'exécutent depuis la racine du dépôt.

### Prérequis

- Git ;
- Docker Desktop, avec au moins 4 Go de mémoire ;
- Python 3.11 ;
- Power BI Desktop, installé depuis le Microsoft Store (Windows uniquement) ;
- les ports 5433 et 8080 libres sur le poste.

### 1. Configurer les secrets

```bash
git clone https://github.com/Gtoryo/energy-data-platform.git
cd energy-data-platform
cp .env.example .env
```

Dans `.env`, remplacez chaque `change_me` par une valeur secrète. Pour `AIRFLOW_JWT_SECRET`, une longue chaîne aléatoire convient :

```bash
python -c "import secrets; print(secrets.token_urlsafe(32))"
```

| Variable | Rôle |
|---|---|
| `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` | Nom de l'entrepôt et compte qui le possède |
| `POSTGRES_HOST`, `POSTGRES_PORT` | Adresse de l'entrepôt vue du poste : `127.0.0.1` et `5433` |
| `AIRFLOW_DB_PASSWORD` | Mot de passe de la base interne d'Airflow |
| `AIRFLOW_JWT_SECRET` | Clé secrète partagée par les composants d'Airflow |
| `AIRFLOW_ADMIN_USER`, `AIRFLOW_ADMIN_PASSWORD` | Compte de l'interface d'Airflow |

`.env` n'est pas versionné. Les comptes des deux bases et celui d'Airflow sont créés au premier démarrage : modifier ensuite leurs mots de passe dans `.env` ne les change pas. Le rapport Power BI se connecte au port `5433` : gardez cette valeur.

### 2. Démarrer les services

```bash
docker compose up -d
docker compose ps -a
```

Au premier démarrage, Docker construit l'image Airflow, ce qui prend environ 4 min 30. PostgreSQL crée ensuite la couche RAW à partir de `database/init/01_raw.sql`.

Résultat attendu :
- `postgres`, `airflow-db`, `airflow-apiserver`, `airflow-scheduler` et `airflow-dag-processor` sont à l'état `Up` ;
- `airflow-init` est à l'état `Exited (0)` : il s'arrête normalement après avoir préparé Airflow.

### 3. Installer l'environnement Python

```bash
python -m venv .venv
source .venv/Scripts/activate
pip install -r requirements-dev.txt
```

`requirements-dev.txt` installe les bibliothèques du code d'ingestion, dbt, pytest et ruff. Le code Python et dbt lisent eux-mêmes le fichier `.env`.

### 4. Charger l'historique

Le pipeline quotidien ne relit que les mois récents. L'historique se charge donc une fois, à la main. Au 20/12/2026, les commandes sont les suivantes :

```bash
python ingestion/src/pipeline.py eco2mix-national-cons-def 2021-11 2026-10
python ingestion/src/pipeline.py eco2mix-national-tr 2026-11 2026-12
```

Les deux jeux de données se partagent la période :
- **`eco2mix-national-cons-def`** contient les données consolidées et définitives. On le charge de novembre 2021 au dernier mois consolidé publié (octobre 2026, au 20/12/2026).
- **`eco2mix-national-tr`** contient les données temps réel, à partir du mois qui suit le dernier mois consolidé : un mois consolidé quitte le jeu temps réel. On le charge de ce mois jusqu'au mois en cours.

Adaptez les deux périodes à la date du jour. Le chargement dure environ 5 minutes, à raison d'un lot par mois. Un mois absent du jeu demandé fait échouer son lot avec le message `Aucune ligne reçue pour cette fenêtre` : soit il n'est pas encore publié, soit il est déjà passé du temps réel au consolidé. Les mois précédents restent chargés : corrigez la période, puis relancez la commande.

### 5. Construire l'entrepôt

```bash
cd dbt/energy_warehouse
dbt build
cd ../..
```

Résultat attendu : `PASS=24`, soit 6 tables et vues construites et 18 tests réussis.

### 6. Activer le pipeline quotidien

Ouvrez <http://127.0.0.1:8080> et connectez-vous avec `AIRFLOW_ADMIN_USER` et `AIRFLOW_ADMIN_PASSWORD`.

Un nouveau DAG est en pause par défaut : activez `energy_data_pipeline` avec l'interrupteur placé devant son nom. Il s'exécutera ensuite chaque jour à 6 h, heure de Paris. S'il est activé après 6 h, l'exécution du jour démarre aussitôt.

### 7. Ouvrir le tableau de bord

1. Ouvrez `powerbi/energy_dashboard.pbip` avec Power BI Desktop. Le rapport s'ouvre sans données, car elles ne sont pas versionnées.
2. Cliquez sur **Accueil > Actualiser**.
3. Quand Power BI demande les identifiants de l'entrepôt, choisissez **Base de données**, puis saisissez `POSTGRES_USER` et `POSTGRES_PASSWORD`.
4. Acceptez la connexion non chiffrée : l'entrepôt n'est joignable que depuis le poste.

Le rapport compte trois pages : Consommation, Production et carbone, et Prévision.

## Exploitation

### Pipeline quotidien

Chaque jour à 6 h, heure de Paris, le DAG `energy_data_pipeline` lance trois tâches :
1. **`load_raw_tr`** relit le mois précédent et le mois en cours du jeu temps réel.
2. **`load_raw_cons_def`** relit, en même temps, les 12 derniers mois publiés du jeu consolidé.
3. **`dbt_build`** reconstruit ensuite l'entrepôt et exécute les tests, seulement si les deux chargements ont réussi.

Une exécution dure une à deux minutes. Si le poste est éteint à 6 h, elle est lancée au démarrage suivant, sans rattraper les jours manqués. Après un arrêt de plusieurs jours, Airflow peut en lancer deux : la première exécution manquée, puis la plus récente. Elles s'exécutent l'une après l'autre, jamais en même temps.

Les services redémarrent seuls avec Docker Desktop. Pour cela, Docker Desktop doit démarrer à l'ouverture de la session Windows (réglage **Start Docker Desktop when you sign in**).

### Surveiller

**Dans Airflow**, la grille de la page du DAG montre chaque exécution et chaque tâche. Une tâche en échec est relancée deux fois, à 5 minutes d'intervalle. Après le dernier échec, elle passe en rouge et son journal contient une ligne `ALERTE`.

**Le carnet des lots** enregistre chaque chargement d'un mois, avec son statut et ses volumes :

```bash
docker compose exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select lot_id, jeu, fenetre_debut, statut, nb_lignes_recues, nb_lignes_inserees, nb_lignes_modifiees from raw.lots_ingestion order by lot_id desc limit 10"'
```

Le statut `en_cours` signale un chargement interrompu. Un lot en `echec` porte le message de l'erreur dans la colonne `message_erreur`.

### Réparer un échec

1. Lisez le journal de la dernière tentative pour trouver la cause.
2. Corrigez-la. Par exemple, si l'entrepôt était arrêté, redémarrez-le avec `docker compose start postgres`.
3. Dans Airflow, ouvrez l'exécution en échec. Cliquez sur le bouton à la flèche en cercle, en haut à droite (raccourci Maj+C), puis sur **Confirm** dans la fenêtre **Clear Dag Run**. Ses tâches repartent dans la même exécution.

Relancer est sans danger, car le chargement est idempotent : une ligne déjà chargée n'est réécrite que si la source l'a modifiée. En ligne de commande, `airflow tasks clear` sans dates réinitialise toutes les exécutions : préférez l'interface.

### Charger une période à la main

```bash
python ingestion/src/pipeline.py eco2mix-national-cons-def 2025-01 2025-03
python ingestion/src/pipeline.py eco2mix-national-cons-def --recent 12
```

Une période s'écrit sous la forme `AAAA-MM AAAA-MM`, du premier au dernier mois inclus. Chacun de ses mois doit être publié dans le jeu demandé (voir l'étape 4 de l'installation). L'option `--recent N` relit les N derniers mois publiés du jeu. Reconstruisez ensuite l'entrepôt avec `dbt build`, ou attendez l'exécution du lendemain.

### Actualiser le tableau de bord

En mode Import, le rapport montre les données de sa dernière actualisation. Après l'exécution du matin, cliquez sur **Accueil > Actualiser**.

### Tests et contrôle du code

```bash
ruff check .
pytest
```

`pytest` exécute 30 tests :
- 20 tests unitaires ;
- 10 tests d'intégration, qui demandent que l'entrepôt soit démarré. Chacun travaille dans une transaction annulée à la fin, sans laisser de trace.

Les 18 tests des données s'exécutent avec `dbt build`.

Les 2 tests des DAG s'exécutent dans l'image d'Airflow, car Airflow ne s'installe pas sous Windows :

```bash
bash ci/tester_dags.sh
```

### Intégration continue

À chaque pull request, et à chaque mise à jour de `main` ou de `develop`, GitHub Actions exécute deux contrôles (`.github/workflows/ci.yml`) :
- **Python et dbt** : `ruff check .`, puis `pytest` sur une base PostgreSQL neuve, puis `dbt build` sur un échantillon de RAW (`ci/raw_echantillon.csv`) ;
- **Import des DAG** : les tests des DAG, dans l'image d'Airflow.

### Arrêter, redémarrer, mettre à jour

| Action | Commande |
|---|---|
| Arrêter les services en gardant les données | `docker compose stop` |
| Redémarrer les services | `docker compose up -d` |
| Prendre en compte un changement de `requirements.txt` ou de `dbt/requirements.txt` | `docker compose build`, puis `docker compose up -d` |

Les dossiers `ingestion`, `dbt` et `airflow/dags` sont montés dans les conteneurs. Une modification du code est donc prise en compte à l'exécution suivante, sans reconstruire l'image.

> **Attention :** `docker compose down -v` supprime les volumes, c'est-à-dire tout l'entrepôt et l'historique d'Airflow. Ne l'utilisez que pour repartir de zéro. Il faut alors recharger l'historique (étape 4).

## Documentation

| Document | Contenu |
|---|---|
| [docs/specifications.md](docs/specifications.md) | Cahier des charges : besoins, règles de gestion, indicateurs, critères d'acceptation |
| [docs/api_study.md](docs/api_study.md) | Étude de l'API éCO2mix : jeux de données, champs, granularité, particularités |
| [docs/architecture.md](docs/architecture.md) | Architecture : décisions de conception, validation et limites de chaque étape |
| [docs/data_dictionary.md](docs/data_dictionary.md) | Dictionnaire de données : tables, colonnes et définitions des indicateurs |

## Source des données

Source : RTE — éCO2mix, données publiées sur ODRÉ (odre.opendatasoft.com), sous Licence Ouverte v2.0 (Etalab).
