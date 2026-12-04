select
    date_heure,
    date_locale as date,
    heure_locale as heure,
    extract(hour from heure_locale)::int as tranche_horaire,
    nature,
    duree_h,
    consommation as consommation_mw,
    consommation * duree_h as consommation_mwh,
    prevision_j1 as prevision_j1_mw,
    prevision_j as prevision_j_mw,
    taux_co2 as taux_co2_g_par_kwh
from {{ ref('stg_eco2mix_instants') }}
where consommation is not null
