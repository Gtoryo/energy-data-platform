# Dictionnaire de données

Version 1.0 du 01/12/2026. Ce document décrit les tables de l'entrepôt, leurs colonnes et la définition des indicateurs du tableau de bord (livrable du §19 du cahier des charges). Les choix de conception sont justifiés dans `docs/architecture.md`.

## Conventions

- **Puissance (MW).** La source publie, pour chaque intervalle, une puissance moyenne en mégawatts.
- **Énergie (MWh, TWh).** L'énergie est le produit de la puissance par la durée de l'intervalle. 1 TWh = 1 000 000 MWh.
- **Intervalle.** Il dure 30 minutes pour les données consolidées et définitives, et 15 minutes pour les données temps réel. Un instant désigne le début d'un intervalle.
- **Heure.** `date_heure` est un instant absolu, de type `timestamptz`, que la source publie en UTC. Les colonnes `date`, `heure` et `tranche_horaire` sont en heure de Paris.
- **Unités dans les noms.** Une colonne de mesure porte son unité dans son nom : `_mw`, `_mwh`, `_h`, `_g_par_kwh`.

### Natures des données

Une même période est publiée d'abord en temps réel, puis consolidée, puis définitive. Quand un instant existe en plusieurs versions, l'entrepôt garde celle de meilleur rang.

| Nature | Jeu de la source | Intervalle | Période chargée, au 01/12/2026 | Rang |
|---|---|---|---|---|
| Données définitives | `eco2mix-national-cons-def` | 30 min | 11/2021 à 12/2025 | 1, la plus fiable |
| Données consolidées | `eco2mix-national-cons-def` | 30 min | 01/2026 à 08/2026 | 2 |
| Données temps réel | `eco2mix-national-tr` | 15 min | Depuis 09/2026 | 3 |

## Couche analytics

Ces tables sont lues par Power BI. dbt les reconstruit à chaque exécution de `dbt build`.

### `analytics.fct_consommation`

Une ligne par instant où la consommation est mesurée : 93 487 lignes au 01/12/2026. La clé est `date_heure`.

| Colonne | Type | Unité | Description | Tests dbt |
|---|---|---|---|---|
| `date_heure` | `timestamptz` | – | Début de l'intervalle de mesure. | `unique`, `not_null` |
| `date` | `date` | – | Jour de la mesure, en heure de Paris. Relie la ligne à `dim_date`. | `relationships` |
| `heure` | `time` | – | Heure de début de l'intervalle, en heure de Paris, par exemple 19:30. | – |
| `tranche_horaire` | `integer` | – | Tranche d'une heure, en heure de Paris : 0 pour 0 h à 1 h, …, 23 pour 23 h à minuit. | `not_null` |
| `nature` | `text` | – | Nature de la donnée retenue pour cet instant. | – |
| `duree_h` | `numeric` | h | Durée de l'intervalle : 0,5 pour les données consolidées et définitives, 0,25 pour le temps réel. | – |
| `consommation_mw` | `numeric` | MW | Puissance moyenne consommée sur l'intervalle. | – |
| `consommation_mwh` | `numeric` | MWh | Énergie consommée : `consommation_mw` × `duree_h`. | `not_null` |
| `prevision_j1_mw` | `numeric` | MW | Consommation prévue par RTE la veille (J-1) pour cet intervalle. | – |
| `prevision_j_mw` | `numeric` | MW | Consommation prévue par RTE le jour même (J). | – |
| `taux_co2_g_par_kwh` | `numeric` | g/kWh | Estimation par RTE des émissions de CO2 de la production d'électricité en France, par kWh produit. | – |

Le test `assert_jours_de_24_heures_au_plus` vérifie en plus qu'aucun jour ne cumule plus de 24 heures de mesures.

### `analytics.fct_production`

Une ligne par instant mesuré et par filière, soit 8 lignes par instant : 747 896 lignes au 01/12/2026. La clé est le couple `date_heure` et `filiere`.

| Colonne | Type | Unité | Description | Tests dbt |
|---|---|---|---|---|
| `date_heure` | `timestamptz` | – | Début de l'intervalle de mesure. | – |
| `date` | `date` | – | Jour de la mesure, en heure de Paris. Relie la ligne à `dim_date`. | `relationships` |
| `heure` | `time` | – | Heure de début de l'intervalle, en heure de Paris. | – |
| `nature` | `text` | – | Nature de la donnée retenue pour cet instant. | – |
| `duree_h` | `numeric` | h | Durée de l'intervalle : 0,5 ou 0,25. | – |
| `filiere` | `text` | – | Code de la filière. Relie la ligne à `dim_filiere`. | `not_null`, `relationships` |
| `production_mw` | `numeric` | MW | Puissance moyenne produite par la filière sur l'intervalle. | – |
| `production_mwh` | `numeric` | MWh | Énergie produite : `production_mw` × `duree_h`. | `not_null` |

### `analytics.dim_date`

Une ligne par jour, en années complètes : du 01/01/2021 au 31/12/2026, soit 2 191 lignes. Les bornes sont lues dans les données : le calendrier s'étend de lui-même quand une nouvelle année est chargée. Le test `assert_dim_date_continue` vérifie qu'il n'a pas de trou et qu'il couvre des années complètes.

| Colonne | Type | Description | Tests dbt |
|---|---|---|---|
| `date` | `date` | Jour du calendrier. C'est la clé de la table. | `unique`, `not_null` |
| `annee` | `integer` | Année, par exemple 2024. | – |
| `trimestre` | `integer` | Trimestre, de 1 à 4. | – |
| `mois` | `integer` | Mois, de 1 à 12. | – |
| `nom_mois` | `text` | Nom du mois en français, de Janvier à Décembre. Power BI le trie selon `mois`. | – |
| `jour_semaine` | `integer` | Jour de la semaine selon la norme ISO : 1 pour lundi, …, 7 pour dimanche. | – |
| `nom_jour` | `text` | Nom du jour en français, de Lundi à Dimanche. Power BI le trie selon `jour_semaine`. | – |
| `est_weekend` | `boolean` | Vrai le samedi et le dimanche. | – |
| `saison` | `text` | Saison météorologique : Hiver (décembre à février), Printemps (mars à mai), Été (juin à août) ou Automne (septembre à novembre). | – |

### `analytics.dim_filiere`

Une ligne par filière de production. La table est chargée depuis le fichier versionné `dbt/energy_warehouse/seeds/dim_filiere.csv`.

| Colonne | Type | Description | Tests dbt |
|---|---|---|---|
| `filiere` | `text` | Code de la filière, identique au nom du champ dans la source. C'est la clé de la table. | `unique`, `not_null` |
| `libelle` | `text` | Nom affiché dans le tableau de bord. | – |
| `categorie` | `text` | Nucléaire, Renouvelable ou Fossile. | – |
| `est_renouvelable` | `boolean` | Vrai pour les filières renouvelables. | – |
| `est_bas_carbone` | `boolean` | Vrai pour les filières renouvelables et le nucléaire. | – |

Contenu de la table :

| `filiere` | `libelle` | `categorie` | `est_renouvelable` | `est_bas_carbone` |
|---|---|---|---|---|
| `nucleaire` | Nucléaire | Nucléaire | faux | vrai |
| `eolien` | Éolien | Renouvelable | vrai | vrai |
| `solaire` | Solaire | Renouvelable | vrai | vrai |
| `hydraulique` | Hydraulique | Renouvelable | vrai | vrai |
| `bioenergies` | Bioénergies | Renouvelable | vrai | vrai |
| `gaz` | Gaz | Fossile | faux | faux |
| `charbon` | Charbon | Fossile | faux | faux |
| `fioul` | Fioul | Fossile | faux | faux |

Ce classement suit celui de RTE. L'hydraulique, y compris le turbinage des stations de pompage (STEP), et les bioénergies, y compris l'incinération des déchets, comptent comme renouvelables.

## Indicateurs

Les indicateurs sont des mesures DAX du modèle Power BI (`powerbi/energy_dashboard.SemanticModel`). Chacun se calcule sur les lignes retenues par les filtres de la page : année, saison, jour, tranche horaire, filière, nature des données, etc.

| Indicateur | Unité et format | Définition | Indicateur du §9 |
|---|---|---|---|
| Énergie consommée (TWh) | TWh, 0,00 | Énergie consommée sur la période. | Énergie estimée |
| Durée mesurée (h) | h, 0 | Durée couverte par les mesures de consommation. Sert au calcul des moyennes. | – |
| Puissance moyenne (MW) | MW, 0 | Énergie consommée divisée par la durée mesurée. | Puissance moyenne consommée |
| Puissance maximale (MW) | MW, 0 | Plus forte puissance consommée sur un intervalle de la période. | Puissance maximale |
| Puissance minimale (MW) | MW, 0 | Plus faible puissance consommée sur un intervalle de la période. | Puissance minimale |
| Intensité carbone (g/kWh) | g/kWh, 0,0 | Moyenne du taux de CO2, pondérée par la durée des intervalles. | Intensité carbone moyenne |
| Prévision J-1 (MW) | MW, 0 | Moyenne de la prévision faite la veille, pondérée par la durée. | Écart prévision/réel |
| Écart absolu J-1 (MW) | MW, 0 | Moyenne, pondérée par la durée, de l'écart en valeur absolue entre la prévision J-1 et la consommation réalisée. | Écart prévision/réel |
| Écart relatif J-1 | %, 0,00 % | Écart absolu rapporté à la puissance moyenne consommée. | Écart prévision/réel |
| Production (TWh) | TWh, 0,00 | Énergie produite par les filières retenues par les filtres. | Production par filière |
| Production toutes filières (TWh) | TWh, 0,00 | Énergie produite par les 8 filières, quels que soient les filtres posés sur les filières. | – |
| Part du nucléaire | %, 0,0 % | Production nucléaire divisée par la production toutes filières. | Part du nucléaire |
| Part des renouvelables | %, 0,0 % | Production des filières renouvelables divisée par la production toutes filières. | Part des renouvelables |

### Formules

```dax
Énergie consommée (TWh) =
SUM(fct_consommation[consommation_mwh]) / 1000000

Durée mesurée (h) =
SUM(fct_consommation[duree_h])

Puissance moyenne (MW) =
DIVIDE(SUM(fct_consommation[consommation_mwh]), [Durée mesurée (h)])

Puissance maximale (MW) =
MAX(fct_consommation[consommation_mw])

Puissance minimale (MW) =
MIN(fct_consommation[consommation_mw])

Intensité carbone (g/kWh) =
DIVIDE(
    SUMX(
        fct_consommation,
        fct_consommation[taux_co2_g_par_kwh] * fct_consommation[duree_h]
    ),
    [Durée mesurée (h)]
)

Prévision J-1 (MW) =
DIVIDE(
    SUMX(
        fct_consommation,
        fct_consommation[prevision_j1_mw] * fct_consommation[duree_h]
    ),
    [Durée mesurée (h)]
)

Écart absolu J-1 (MW) =
DIVIDE(
    SUMX(
        fct_consommation,
        ABS(fct_consommation[prevision_j1_mw] - fct_consommation[consommation_mw])
            * fct_consommation[duree_h]
    ),
    [Durée mesurée (h)]
)

Écart relatif J-1 =
DIVIDE([Écart absolu J-1 (MW)], [Puissance moyenne (MW)])

Production (TWh) =
SUM(fct_production[production_mwh]) / 1000000

Production toutes filières (TWh) =
CALCULATE([Production (TWh)], REMOVEFILTERS(dim_filiere))

Part du nucléaire =
DIVIDE(
    CALCULATE(
        [Production (TWh)],
        REMOVEFILTERS(dim_filiere),
        dim_filiere[filiere] = "nucleaire"
    ),
    [Production toutes filières (TWh)]
)

Part des renouvelables =
DIVIDE(
    CALCULATE(
        [Production (TWh)],
        REMOVEFILTERS(dim_filiere),
        dim_filiere[est_renouvelable] = TRUE()
    ),
    [Production toutes filières (TWh)]
)
```

### Règles de lecture

- **Moyennes pondérées par la durée.** Une demi-heure pèse deux fois plus qu'un quart d'heure. Une moyenne simple donnerait autant de poids à chaque ligne, et fausserait les périodes qui mêlent les deux durées.
- **Maximum et minimum.** Ils portent sur des puissances moyennes sur 30 minutes, ou 15 minutes en temps réel, et non sur des valeurs instantanées. À consommation égale, un maximum calculé sur des quarts d'heure peut donc être un peu plus élevé.
- **Production totale.** C'est la somme des 8 filières principales. Elle ne compte ni le pompage, ni le stockage par batterie, ni les échanges avec les pays voisins.
- **Parts.** Elles sont toujours rapportées à la production toutes filières. Sélectionner une filière ou une catégorie ne les modifie pas.
- **Intensité carbone.** C'est la valeur publiée par RTE, et non un calcul à partir de la production. Elle décrit l'ensemble du système électrique : un filtre sur la filière ne la modifie pas.
- **Écart de prévision.** Il se lit sur les données temps réel, la nature par défaut de la page Prévision. Les données consolidées et définitives sont révisées après la prévision, et elles la dépassent d'environ 2 % (voir `docs/architecture.md`).
- **Données récentes.** Les mois en temps réel peuvent encore être corrigés par la source. Ils seront ensuite remplacés par leur version consolidée.

## Couche staging

Ces vues ne stockent rien : elles reflètent toujours le contenu de RAW.

### `staging.stg_eco2mix`

Une ligne par ligne de `raw.eco2mix_national`, avec ses mesures typées.

| Colonne | Type | Description |
|---|---|---|
| `jeu`, `date_locale`, `heure_locale` | `text`, `date`, `time` | Clé de la ligne dans RAW. |
| `date_heure` | `timestamptz` | Instant de la mesure, converti sans tolérance : un horodatage invalide arrête la construction. |
| `nature` | `text` | Nature de la donnée, telle que publiée. |
| `rang_nature` | `integer` | Rang de la nature : 1 pour définitive, 2 pour consolidée, 3 pour temps réel. Vide pour une nature inconnue, ce que signale un test `not_null`. |
| `est_fantome` | `boolean` | Vrai quand la date et l'heure locales ne correspondent pas à `date_heure` convertie en heure de Paris. Cela concerne 4 lignes publiées chaque année lors du passage à l'heure d'été. |
| `perimetre` | `text` | Périmètre géographique : toujours `France`. |
| 36 mesures | `numeric` | Voir le tableau suivant. Une valeur non numérique, comme `ND`, devient vide. |
| `lot_id` | `bigint` | Dernier lot qui a écrit la ligne. |

| Groupe | Colonnes | Unité | Remarques |
|---|---|---|---|
| Consommation et prévisions | `consommation`, `prevision_j1`, `prevision_j` | MW | Les prévisions sont publiées tous les quarts d'heure, y compris pour les instants à venir. |
| Production par filière | `nucleaire`, `eolien`, `solaire`, `hydraulique`, `gaz`, `charbon`, `fioul`, `bioenergies` | MW | Reprises dans `fct_production`. |
| Détail des filières | `eolien_terrestre`, `eolien_offshore`, `fioul_tac`, `fioul_cogen`, `fioul_autres`, `gaz_tac`, `gaz_cogen`, `gaz_ccg`, `gaz_autres`, `hydraulique_fil_eau_eclusee`, `hydraulique_lacs`, `hydraulique_step_turbinage`, `bioenergies_dechets`, `bioenergies_biomasse`, `bioenergies_biogaz` | MW | `eolien_terrestre` et `eolien_offshore` n'existent qu'en temps réel. |
| Stockage | `pompage`, `stockage_batterie`, `destockage_batterie` | MW | `pompage` et `stockage_batterie` sont négatifs ou nuls : ils consomment. `destockage_batterie` est positif ou nul. Les batteries n'existent qu'en temps réel. |
| Échanges | `ech_physiques`, `ech_comm_angleterre`, `ech_comm_espagne`, `ech_comm_italie`, `ech_comm_suisse`, `ech_comm_allemagne_belgique` | MW | Négatif pour un export, positif pour un import. Les échanges commerciaux sont des valeurs horaires, recopiées sur chaque intervalle de l'heure. |
| Carbone | `taux_co2` | g/kWh | Repris dans `fct_consommation`. |

Dans les données consolidées et définitives, les mesures sont publiées toutes les 30 minutes : elles sont vides aux quarts d'heure intermédiaires, qui ne portent que des prévisions.

### `staging.stg_eco2mix_instants`

Une ligne par instant, hors lignes fantômes, dans sa version de meilleur rang. `date_heure` y est unique. Elle a les mêmes colonnes que `stg_eco2mix`, plus `duree_h` : 0,25 pour le temps réel, 0,5 sinon.

Elle contient aussi des instants sans consommation mesurée : les quarts d'heure intermédiaires et les instants à venir, qui ne portent que des prévisions. Les tables de faits les écartent.

## Couche RAW

Copie fidèle des réponses de l'API, créée par `database/init/01_raw.sql`.

### `raw.lots_ingestion`

Le carnet des chargements : une ligne par lot, c'est-à-dire un jeu de données et une fenêtre d'un mois.

| Colonne | Type | Description |
|---|---|---|
| `lot_id` | `bigint` | Numéro du lot, attribué par PostgreSQL. C'est la clé de la table. |
| `jeu` | `text` | Jeu de données chargé. |
| `fenetre_debut` | `timestamptz` | Début de la fenêtre extraite, inclus. |
| `fenetre_fin` | `timestamptz` | Fin de la fenêtre extraite, exclue. |
| `statut` | `text` | `en_cours`, `succes` ou `echec`. |
| `demarre_le` | `timestamptz` | Début du chargement. |
| `termine_le` | `timestamptz` | Fin du chargement. Vide si le chargement est en cours ou a été interrompu. |
| `nb_lignes_recues` | `integer` | Nombre de lignes reçues de l'API. |
| `nb_lignes_inserees` | `integer` | Nombre de lignes nouvelles. |
| `nb_lignes_modifiees` | `integer` | Nombre de lignes déjà présentes et modifiées par la source. |
| `message_erreur` | `text` | Type et message de l'erreur, en cas d'échec. |

### `raw.eco2mix_national`

Un enregistrement de la source, dans sa dernière version reçue. La clé est `(jeu, date_locale, heure_locale)`.

| Colonne | Type | Description |
|---|---|---|
| `jeu` | `text` | Jeu de données d'origine. |
| `date_locale` | `date` | Date de l'enregistrement, en heure de Paris (champ `date` de la source). |
| `heure_locale` | `time` | Heure de l'enregistrement, en heure de Paris (champ `heure` de la source). |
| `payload` | `jsonb` | Enregistrement complet, tel que reçu de l'API. |
| `lot_id` | `bigint` | Dernier lot qui a écrit la ligne (voir `raw.lots_ingestion`). |
| `insere_le` | `timestamptz` | Date d'insertion de la ligne. |
| `modifie_le` | `timestamptz` | Date de la dernière modification. Vide si la ligne n'a jamais changé. |
