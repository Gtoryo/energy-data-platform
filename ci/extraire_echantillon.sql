-- Extrait de RAW l'échantillon utilisé par l'intégration continue.
-- Trois journées : le passage à l'heure d'été (23 heures, 4 enregistrements
-- fantômes), le retour à l'heure d'hiver, et le premier jour du temps réel.
-- Depuis la racine du dépôt, l'entrepôt démarré :
--   docker compose exec -T postgres \
--     sh -c 'psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB"' \
--     < ci/extraire_echantillon.sql > ci/raw_echantillon.csv

copy (
    select jeu, date_locale, heure_locale, payload
    from raw.eco2mix_national
    where (jeu = 'eco2mix-national-cons-def'
           and date_locale in ('2025-03-30', '2025-10-26'))
       or (jeu = 'eco2mix-national-tr'
           and date_locale = (select min(date_locale)
                              from raw.eco2mix_national
                              where jeu = 'eco2mix-national-tr'))
    order by jeu, date_locale, heure_locale
) to stdout with (format csv, header);
