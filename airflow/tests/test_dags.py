"""Vérifie que les fichiers de DAG se chargent sans erreur."""

from pathlib import Path

import pytest
from airflow.dag_processing.dagbag import DagBag

DOSSIER_DAGS = Path(__file__).parents[1] / "dags"


@pytest.fixture(scope="module")
def dagbag():
    return DagBag(dag_folder=DOSSIER_DAGS)


def test_aucune_erreur_d_import(dagbag):
    assert dagbag.import_errors == {}


def test_dags_attendus(dagbag):
    assert sorted(dagbag.dag_ids) == [
        "check_environment",
        "energy_data_pipeline",
    ]
