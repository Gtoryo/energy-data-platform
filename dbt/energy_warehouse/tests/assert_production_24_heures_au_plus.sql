-- Pour chaque filière, un jour ne doit pas compter plus de 24 heures de mesures.
-- Renvoie les couples fautifs : des heures comptées deux fois les font apparaître.
select
    date,
    filiere,
    sum(duree_h) as heures
from {{ ref('fct_production') }}
group by date, filiere
having sum(duree_h) > 24
