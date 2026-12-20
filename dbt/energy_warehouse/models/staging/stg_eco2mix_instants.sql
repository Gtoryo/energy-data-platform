select distinct on (date_heure)
    *,
    case when rang_nature = 3 then 0.5 else 0.25 end as duree_h
from {{ ref('stg_eco2mix') }}
where not est_fantome
order by date_heure, rang_nature
