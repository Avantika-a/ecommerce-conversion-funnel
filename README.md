# E-commerce Conversion Funnel (GA4 + BigQuery SQL)

Building a purchase funnel step by step with SQL on Google Analytics 4 event data from the **Google Merchandise Store** — about 4.3 million raw events from 2020-11-01 to 2021-01-31, in BigQuery's public GA4 sample dataset.

> **Status:** the SQL and the runner are complete. Charts and result tables appear in `images/` and `results/RESULTS.md` once you run `run_queries.py` against your own (free) BigQuery project — see *Run it*.

## Questions answered

| Query | Question |
|---|---|
| `dataset_overview` | How many users, sessions, purchases and how much revenue are in the sample? |
| `funnel_users` | How many users reach each step (session → view item → cart → checkout → shipping → payment → purchase)? |
| `funnel_sequential` | Same funnel, but **strictly ordered** by event timestamp per user — where is the biggest drop-off? |
| `funnel_by_device` | Do desktop, mobile and tablet users convert differently? |
| `funnel_by_channel` | Which traffic medium (organic, cpc, referral…) brings buyers rather than browsers? |
| `weekly_conversion` | How did conversion move through the holiday season? |
| `item_view_to_purchase` | Which product categories get looked at but not bought? |

## SQL techniques used

- **Wildcard tables** (`events_*`) to query 92 daily export tables at once
- **`UNNEST`** on GA4's nested `event_params` (session IDs) and `items` (product categories)
- **Conditional aggregation** (`COUNTIF`, `MIN(IF(...))`, `MAX(IF(...))`) to pivot events into one row per user
- **Window functions** (`LAG`, `FIRST_VALUE`) for step-to-step and overall conversion rates
- **Open vs closed funnels**: counting users who ever did a step vs. users who did every step in order

## Charts

`run_queries.py` draws three charts into `images/`: the sequential funnel (users at each step with step-to-step conversion), purchase conversion by device, and weekly conversion through the holiday season. Add them here once generated:

```markdown
![Sequential funnel](images/funnel_sequential.png)
![Conversion by device](images/conversion_by_device.png)
![Weekly conversion](images/weekly_conversion.png)
```

## Purchase-propensity model in BigQuery ML (`sql/bqml_propensity.sql`)

A script that trains **logistic regression** and **boosted-tree** classifiers inside BigQuery to predict which users will purchase next month.

- **Out-of-time design.** Features come from November 2020 behaviour, and the label is a purchase in December. The models are then evaluated on December behaviour, with January purchases as the label, so the test month is entirely unseen.
- **Features:**
  - sessions, active days and days since the last visit
  - page views, item views, add-to-carts, checkouts
  - past purchases and revenue
  - engaged time
  - main device, traffic medium and country
- **Outputs:** `ML.EVALUATE` (ROC AUC, precision, recall, log loss) for both models, a lift table by score decile, and `ML.FEATURE_IMPORTANCE`.

**Status: written but not yet run.** Running it needs a Google Cloud project, and it fits in the free tier. Replace `YOUR_PROJECT.ga4_ml` with a dataset you own and run the file as one BigQuery script. Results are added here after the first run. No metrics are claimed until then.

## Run it

1. Open the [BigQuery sandbox](https://console.cloud.google.com/bigquery) (free, no credit card) and create a project. Note its project ID.
2. Install the Google Cloud CLI and sign in: `gcloud auth application-default login`
3. Run:

```bash
pip install -r requirements.txt
python run_queries.py --project YOUR_GCP_PROJECT_ID
```

Or paste any block from `sql/queries.sql` straight into the BigQuery console.

`python run_queries.py --from-csv` redraws the charts from saved CSVs without querying again.

## Data

[GA4 sample e-commerce dataset](https://developers.google.com/analytics/bigquery/web-ecommerce-demo-dataset) — `bigquery-public-data.ga4_obfuscated_sample_ecommerce`. The data is obfuscated by Google (some values are replaced with placeholders such as `<Other>` or `(data deleted)`), so treat absolute numbers as illustrative.

**Tools:** Google BigQuery, Standard SQL, BigQuery ML, Python, pandas, matplotlib
