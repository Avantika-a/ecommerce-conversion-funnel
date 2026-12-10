-- Purchase-propensity model in BigQuery ML on the GA4 obfuscated e-commerce sample.
-- Question: from a user's behaviour in one month, how likely are they to purchase in the next month?
--
-- Out-of-time design (no leakage):
--   train: features from Nov 2020, label = purchased in Dec 2020
--   test:  features from Dec 2020, label = purchased in Jan 2021
-- Replace `YOUR_PROJECT.ga4_ml` with a dataset you own (create it first in the US location).
-- Cost: the sample is ~4 GB; these statements scan it a few times (well inside the 1 TB free tier).
-- Runs in the free BigQuery sandbox (results in results/propensity_*.csv; training took ~19 min).

-- Run the whole file as one BigQuery script (DECLARE must come first).
-- 1. Feature table builder, parameterised by month ------------------------------------------------
DECLARE months ARRAY<STRUCT<split STRING, feat_start STRING, feat_end STRING, label_start STRING, label_end STRING>>
  DEFAULT [STRUCT('train', '20201101', '20201130', '20201201', '20201231'),
           STRUCT('test',  '20201201', '20201231', '20210101', '20210131')];

CREATE SCHEMA IF NOT EXISTS `YOUR_PROJECT.ga4_ml` OPTIONS (location = 'US');

CREATE OR REPLACE TABLE `YOUR_PROJECT.ga4_ml.propensity_features` AS
WITH windows AS (SELECT * FROM UNNEST(months)),
events AS (
  SELECT w.split, e.user_pseudo_id, e.event_name, e.event_date, e.event_timestamp,
         e.device.category AS device, e.geo.country AS country, e.traffic_source.medium AS medium,
         (SELECT value.int_value FROM UNNEST(e.event_params) WHERE key = 'ga_session_id') AS session_id,
         (SELECT value.int_value FROM UNNEST(e.event_params) WHERE key = 'engagement_time_msec') AS engagement_ms,
         e.ecommerce.purchase_revenue_in_usd AS revenue
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` e
  JOIN windows w ON e._TABLE_SUFFIX BETWEEN w.feat_start AND w.feat_end
),
labels AS (
  SELECT DISTINCT w.split, e.user_pseudo_id
  FROM `bigquery-public-data.ga4_obfuscated_sample_ecommerce.events_*` e
  JOIN windows w ON e._TABLE_SUFFIX BETWEEN w.label_start AND w.label_end
  WHERE e.event_name = 'purchase'
)
SELECT
  ev.split, ev.user_pseudo_id,
  COUNT(DISTINCT session_id)                                         AS sessions,
  COUNT(DISTINCT event_date)                                         AS active_days,
  COUNTIF(event_name = 'page_view')                                  AS page_views,
  COUNTIF(event_name = 'view_item')                                  AS item_views,
  COUNTIF(event_name = 'add_to_cart')                                AS add_to_carts,
  COUNTIF(event_name = 'begin_checkout')                             AS checkouts,
  COUNTIF(event_name = 'purchase')                                   AS purchases,
  IFNULL(SUM(revenue), 0)                                            AS revenue_usd,
  IFNULL(SUM(engagement_ms), 0) / 1000                               AS engaged_seconds,
  DATE_DIFF(PARSE_DATE('%Y%m%d', ANY_VALUE(w.feat_end)),
            PARSE_DATE('%Y%m%d', MAX(event_date)), DAY)              AS days_since_last_visit,
  APPROX_TOP_COUNT(device, 1)[OFFSET(0)].value                       AS device,
  APPROX_TOP_COUNT(medium, 1)[OFFSET(0)].value                       AS medium,
  APPROX_TOP_COUNT(country, 1)[OFFSET(0)].value                      AS country,
  l.user_pseudo_id IS NOT NULL                                       AS label
FROM events ev
JOIN UNNEST(months) w ON w.split = ev.split
LEFT JOIN labels l ON l.split = ev.split AND l.user_pseudo_id = ev.user_pseudo_id
GROUP BY ev.split, ev.user_pseudo_id, l.user_pseudo_id;

-- 2. Train two models on the November snapshot ---------------------------------------------------
CREATE OR REPLACE MODEL `YOUR_PROJECT.ga4_ml.propensity_logreg`
OPTIONS (model_type = 'LOGISTIC_REG', input_label_cols = ['label'], auto_class_weights = TRUE,
         data_split_method = 'RANDOM', data_split_eval_fraction = 0.2) AS
SELECT * EXCEPT (split, user_pseudo_id) FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'train';

CREATE OR REPLACE MODEL `YOUR_PROJECT.ga4_ml.propensity_xgb`
OPTIONS (model_type = 'BOOSTED_TREE_CLASSIFIER', input_label_cols = ['label'], auto_class_weights = TRUE,
         max_iterations = 200, early_stop = TRUE, learn_rate = 0.1, max_tree_depth = 6, subsample = 0.8,
         data_split_method = 'RANDOM', data_split_eval_fraction = 0.2) AS
SELECT * EXCEPT (split, user_pseudo_id) FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'train';

-- 3. Evaluate both on the unseen December -> January snapshot -------------------------------------
-- name: propensity_evaluation
SELECT 'logistic_regression' AS model, * FROM ML.EVALUATE(MODEL `YOUR_PROJECT.ga4_ml.propensity_logreg`,
  (SELECT * EXCEPT (split, user_pseudo_id) FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'))
UNION ALL
SELECT 'boosted_tree', * FROM ML.EVALUATE(MODEL `YOUR_PROJECT.ga4_ml.propensity_xgb`,
  (SELECT * EXCEPT (split, user_pseudo_id) FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'));

-- 3b. Exact rank-based (Mann-Whitney) AUC for both models and two rule-based baselines ------------
-- ML.EVALUATE's roc_auc is computed from binned thresholds; this checks it exactly, ties averaged.
-- name: propensity_auc_exact
WITH s AS (
  SELECT 'boosted_tree' AS model, label, (SELECT p.prob FROM UNNEST(predicted_label_probs) AS p WHERE p.label) AS score
  FROM ML.PREDICT(MODEL `YOUR_PROJECT.ga4_ml.propensity_xgb`, (SELECT * FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'))
  UNION ALL
  SELECT 'logistic_regression', label, (SELECT p.prob FROM UNNEST(predicted_label_probs) AS p WHERE p.label)
  FROM ML.PREDICT(MODEL `YOUR_PROJECT.ga4_ml.propensity_logreg`, (SELECT * FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'))
  UNION ALL  -- baseline: more recent visitors are more likely to buy
  SELECT 'baseline_recency', label, -CAST(days_since_last_visit AS FLOAT64)
  FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'
  UNION ALL  -- baseline: rank by deepest funnel step reached (purchase > checkout > cart > views)
  SELECT 'baseline_funnel_depth', label,
         CAST(purchases * 1000 + checkouts * 100 + add_to_carts * 10 + LEAST(item_views, 9) AS FLOAT64)
  FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'
),
r AS (
  SELECT model, label,
         (RANK() OVER (PARTITION BY model ORDER BY score) * 2
          + COUNT(*) OVER (PARTITION BY model, CAST(score AS STRING)) - 1) / 2 AS avg_rank
  FROM s
)
SELECT model, COUNT(*) AS users, COUNTIF(label) AS positives,
       ROUND((SUM(IF(label, avg_rank, 0)) - COUNTIF(label) * (COUNTIF(label) + 1) / 2)
             / (COUNTIF(label) * COUNTIF(NOT label)), 4) AS auc_exact
FROM r GROUP BY model ORDER BY auc_exact DESC;

-- 4. Lift by score decile on the test snapshot (the number marketing teams act on) ---------------
-- name: propensity_lift
WITH scored AS (
  SELECT label, (SELECT p.prob FROM UNNEST(predicted_label_probs) AS p WHERE p.label) AS p
  FROM ML.PREDICT(MODEL `YOUR_PROJECT.ga4_ml.propensity_xgb`,
       (SELECT * FROM `YOUR_PROJECT.ga4_ml.propensity_features` WHERE split = 'test'))
)
SELECT decile, COUNT(*) AS users, AVG(CAST(label AS INT64)) AS purchase_rate,
       AVG(CAST(label AS INT64)) / (SELECT AVG(CAST(label AS INT64)) FROM scored) AS lift
FROM (SELECT *, NTILE(10) OVER (ORDER BY p DESC) AS decile FROM scored)
GROUP BY decile ORDER BY decile;

-- 5. What the model learned -----------------------------------------------------------------------
-- name: propensity_feature_importance
SELECT * FROM ML.FEATURE_IMPORTANCE(MODEL `YOUR_PROJECT.ga4_ml.propensity_xgb`) ORDER BY importance_gain DESC;
