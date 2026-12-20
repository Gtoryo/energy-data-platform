-- Charge l'échantillon de RAW utilisé par l'intégration continue.
-- À lancer avec psql depuis la racine du dépôt, après database/init/01_raw.sql.

create temporary table echantillon (
    jeu text,
    date_locale date,
    heure_locale time,
    payload jsonb
);

\copy echantillon from 'ci/raw_echantillon.csv' with (format csv, header)

with lot as (
    insert into raw.lots_ingestion (jeu, fenetre_debut, fenetre_fin, statut)
    select 'echantillon-ci', min(date_locale), max(date_locale) + 1, 'succes'
    from echantillon
    returning lot_id
)
insert into raw.eco2mix_national (jeu, date_locale, heure_locale, payload, lot_id)
select e.jeu, e.date_locale, e.heure_locale, e.payload, lot.lot_id
from echantillon as e
cross join lot;
