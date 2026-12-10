-- E-commerce conversion funnel on the GA4 sample dataset (BigQuery Standard SQL).
-- Source: bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*  (Google Merchandise Store,
-- 2020-11-01 to 2021-01-31). Each block starts with "-- name: <id>" so run_queries.py can run them.

-- name: dataset_overview
SELECT
  MIN(PARSE_DATE('%Y%m%d', event_date)) AS first_day,
  MAX(PARSE_DATE('%Y%m%d', event_date)) AS last_day,
  COUNT(*) AS events,
  COUNT(DISTINCT user_pseudo_id) AS users,
  COUNT(DISTINCT CONCAT(user_pseudo_id, CAST((SELECT value.int_value FROM UNNEST(event_params) WHERE key = 'ga_session_id') AS STRING))) AS sessions,
  COUNTIF(event_name = 'purchase') AS purchases,
  ROUND(SUM(IF(event_name = 'purchase', ecommerce.purchase_revenue_in_usd, 0)), 2) AS revenue_usd
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`;

-- name: funnel_users
-- Users reaching each step at least once (open funnel), with step and overall conversion.
WITH steps AS (
  SELECT 1 AS step, 'session_start' AS event_name UNION ALL
  SELECT 2, 'view_item' UNION ALL
  SELECT 3, 'add_to_cart' UNION ALL
  SELECT 4, 'begin_checkout' UNION ALL
  SELECT 5, 'add_shipping_info' UNION ALL
  SELECT 6, 'add_payment_info' UNION ALL
  SELECT 7, 'purchase'
),
counts AS (
  SELECT s.step, s.event_name, COUNT(DISTINCT e.user_pseudo_id) AS users
  FROM steps s
  LEFT JOIN `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` e
    ON e.event_name = s.event_name
  GROUP BY s.step, s.event_name
)
SELECT
  step, event_name, users,
  ROUND(100 * users / LAG(users) OVER (ORDER BY step), 2) AS pct_from_previous_step,
  ROUND(100 * users / FIRST_VALUE(users) OVER (ORDER BY step), 2) AS pct_from_first_step
FROM counts
ORDER BY step;

-- name: funnel_sequential
-- Closed funnel: a user only counts at a step if they did every earlier step first (by timestamp).
WITH firsts AS (
  SELECT
    user_pseudo_id,
    MIN(IF(event_name = 'view_item',         event_timestamp, NULL)) AS t_view,
    MIN(IF(event_name = 'add_to_cart',       event_timestamp, NULL)) AS t_cart,
    MIN(IF(event_name = 'begin_checkout',    event_timestamp, NULL)) AS t_checkout,
    MIN(IF(event_name = 'add_payment_info',  event_timestamp, NULL)) AS t_payment,
    MIN(IF(event_name = 'purchase',          event_timestamp, NULL)) AS t_purchase
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  GROUP BY user_pseudo_id
),
flags AS (
  SELECT
    t_view IS NOT NULL AS s1,
    t_view IS NOT NULL AND t_cart > t_view AS s2,
    t_view IS NOT NULL AND t_cart > t_view AND t_checkout > t_cart AS s3,
    t_view IS NOT NULL AND t_cart > t_view AND t_checkout > t_cart AND t_payment > t_checkout AS s4,
    t_view IS NOT NULL AND t_cart > t_view AND t_checkout > t_cart AND t_payment > t_checkout AND t_purchase > t_payment AS s5
  FROM firsts
)
SELECT step, step_name, users,
       ROUND(100 * users / LAG(users) OVER (ORDER BY step), 2) AS pct_from_previous_step,
       ROUND(100 * users / FIRST_VALUE(users) OVER (ORDER BY step), 2) AS pct_from_first_step
FROM (
  SELECT 1 AS step, 'view_item' AS step_name, COUNTIF(s1) AS users FROM flags UNION ALL
  SELECT 2, 'add_to_cart',      COUNTIF(s2) FROM flags UNION ALL
  SELECT 3, 'begin_checkout',   COUNTIF(s3) FROM flags UNION ALL
  SELECT 4, 'add_payment_info', COUNTIF(s4) FROM flags UNION ALL
  SELECT 5, 'purchase',         COUNTIF(s5) FROM flags
)
ORDER BY step;

-- name: funnel_by_device
WITH u AS (
  SELECT device.category AS device, user_pseudo_id,
         MAX(IF(event_name = 'view_item', 1, 0))      AS viewed,
         MAX(IF(event_name = 'add_to_cart', 1, 0))    AS carted,
         MAX(IF(event_name = 'begin_checkout', 1, 0)) AS checkout,
         MAX(IF(event_name = 'purchase', 1, 0))       AS purchased
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  GROUP BY device, user_pseudo_id
)
SELECT device, COUNT(*) AS users, SUM(viewed) AS viewed, SUM(carted) AS carted,
       SUM(checkout) AS checkout, SUM(purchased) AS purchased,
       ROUND(100 * SUM(carted) / NULLIF(SUM(viewed), 0), 2)    AS view_to_cart_pct,
       ROUND(100 * SUM(purchased) / NULLIF(SUM(checkout), 0), 2) AS checkout_to_purchase_pct,
       ROUND(100 * SUM(purchased) / COUNT(*), 2)                AS user_conversion_pct
FROM u
GROUP BY device
ORDER BY users DESC;

-- name: funnel_by_channel
-- First-touch traffic medium of each user (traffic_source is user-scoped in the GA4 export).
WITH u AS (
  SELECT traffic_source.medium AS medium, user_pseudo_id,
         MAX(IF(event_name = 'view_item', 1, 0))  AS viewed,
         MAX(IF(event_name = 'add_to_cart', 1, 0)) AS carted,
         MAX(IF(event_name = 'purchase', 1, 0))   AS purchased
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
  GROUP BY medium, user_pseudo_id
)
SELECT medium, COUNT(*) AS users, SUM(viewed) AS viewed, SUM(carted) AS carted, SUM(purchased) AS purchased,
       ROUND(100 * SUM(purchased) / COUNT(*), 2) AS user_conversion_pct
FROM u
GROUP BY medium
ORDER BY users DESC;

-- name: weekly_conversion
SELECT
  DATE_TRUNC(PARSE_DATE('%Y%m%d', event_date), WEEK(MONDAY)) AS week,
  COUNT(DISTINCT user_pseudo_id) AS users,
  COUNT(DISTINCT IF(event_name = 'purchase', user_pseudo_id, NULL)) AS purchasers,
  ROUND(100 * COUNT(DISTINCT IF(event_name = 'purchase', user_pseudo_id, NULL))
            / COUNT(DISTINCT user_pseudo_id), 2) AS user_conversion_pct,
  ROUND(SUM(IF(event_name = 'purchase', ecommerce.purchase_revenue_in_usd, 0)), 2) AS revenue_usd
FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*`
GROUP BY week
ORDER BY week;

-- name: item_view_to_purchase
-- Which products get viewed but not bought? Uses the nested items array.
-- Grouped by item_name, not item_category: in this sample, view events carry path-style categories
-- ("Home/Apparel/Men's / Unisex/") while purchase events carry flat ones ("Apparel"), so a category
-- join reports ~0 buyers for almost every category. Product names are consistent across events.
WITH item_events AS (
  SELECT e.event_name, e.user_pseudo_id, i.item_name
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` e,
       UNNEST(e.items) AS i
  WHERE e.event_name IN ('view_item', 'add_to_cart', 'purchase')
    AND i.item_name IS NOT NULL AND i.item_name NOT IN ('', '(not set)')
)
SELECT item_name,
       COUNT(DISTINCT IF(event_name = 'view_item', user_pseudo_id, NULL))   AS viewers,
       COUNT(DISTINCT IF(event_name = 'add_to_cart', user_pseudo_id, NULL)) AS carters,
       COUNT(DISTINCT IF(event_name = 'purchase', user_pseudo_id, NULL))    AS buyers,
       ROUND(100 * COUNT(DISTINCT IF(event_name = 'purchase', user_pseudo_id, NULL))
             / NULLIF(COUNT(DISTINCT IF(event_name = 'view_item', user_pseudo_id, NULL)), 0), 2) AS view_to_buy_pct
FROM item_events
GROUP BY item_name
HAVING viewers >= 1000
ORDER BY viewers DESC
LIMIT 15;
