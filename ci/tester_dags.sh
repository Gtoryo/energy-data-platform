#!/usr/bin/env bash
# Charge les DAG dans l'image d'Airflow et lance leurs tests.
# À lancer depuis la racine du dépôt, sur le poste comme dans la CI.
set -euo pipefail

# Git Bash : ne pas convertir /opt/project en chemin Windows.
export MSYS_NO_PATHCONV=1

# Même image que la première ligne de airflow/Dockerfile.
docker run --rm \
    -v "$(pwd):/opt/project:ro" \
    -w /opt/project \
    -e PIP_DISABLE_PIP_VERSION_CHECK=1 \
    apache/airflow:3.4.0-python3.11 \
    bash -c "pip install --quiet pytest==9.2.0 \
        && python -m pytest -p no:cacheprovider airflow/tests"
