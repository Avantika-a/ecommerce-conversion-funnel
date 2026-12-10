# E-commerce Conversion Funnel (GA4 + BigQuery SQL + BigQuery ML)

A purchase funnel built step by step in SQL on Google Analytics 4 event data from the **Google Merchandise Store**, plus a next-month purchase-propensity model trained inside BigQuery ML. Everything below was run on BigQuery's public GA4 sample (`bigquery-public-data.ga4_obfuscated_sample_ecommerce`), in the free BigQuery sandbox.

| | |
|---|---|
| Period | 1 Nov 2020 – 31 Jan 2021 (92 daily tables) |
| Events | 4,295,584 |
| Users / sessions | 270,154 / 360,129 |
| Purchases / revenue | 5,692 / $362,165 |

## Key findings

- **The biggest leak is product page → cart.** Of 61,252 users who viewed a product, only 18.1% added to cart next. After that, each step keeps more people: 37.5% of carts reach checkout, 69.7% of those add payment details, and 81.2% of those buy. Overall, **3.85% of product viewers complete the strictly ordered funnel.**
- **Open vs closed funnel matters.** Counting anyone who ever fired an event, 4,419 users purchased. Requiring the steps in order (view → cart → checkout → payment → purchase), only 2,356 did. The rest skipped steps in the tracking, for example buying via express checkout or carrying a cart over from an earlier session.
- **Device barely matters.** Conversion is 1.60% on desktop, 1.70% on mobile and 1.55% on tablet. View→cart and checkout→purchase rates are within 2.5 points across devices.
- **The holiday peak is sharp.** Weekly user conversion rose from 1.2% in early November to 2.34% in the weeks of 30 Nov and 7 Dec, then fell to 0.65% in the first week of January.
- **By channel,** referral traffic converts best among the readable mediums (1.85%), ahead of direct "(none)" at 1.39%, organic at 1.18% and paid cpc at 0.98%. The obfuscated "(data deleted)" bucket converts at 3.78%, but Google masks what it is.
- **Popular is not the same as bought.** Among the 15 most-viewed products, view-to-buy ranges from 1.57% (Google Zip Hoodie F/C) down to 0%. Two products had more than 9,500 viewers and 2,500 add-to-carts each, but no recorded buyers. This may be a tracking or obfuscation gap rather than real behaviour.

![Sequential funnel](images/funnel_sequential.png)
![Conversion by device](images/conversion_by_device.png)
![Weekly conversion](images/weekly_conversion.png)
![Most-viewed products: viewed vs bought](images/item_view_to_purchase.png)

## Purchase-propensity model in BigQuery ML

**Question:** from a user's behaviour in one month, how likely are they to buy in the next month? `sql/bqml_propensity.sql` trains a **logistic regression** and a **boosted-tree classifier** without the data leaving BigQuery.

**Out-of-time design (no leakage):**

| Split | Features from | Label: purchased in | Users | Buyers |
|---|---|---|---|---|
| Train | Nov 2020 | Dec 2020 | 79,421 | 457 (0.58%) |
| Test (unseen) | Dec 2020 | Jan 2021 | 104,315 | 221 (0.21%) |

**Features:**
- Activity: sessions, active days, days since the last visit, engaged seconds
- Funnel depth: page views, item views, add-to-carts, checkouts
- History: past purchases and revenue
- Context: main device, traffic medium and country

Classes are re-weighted (`auto_class_weights`) because buyers are rare.

### Results on the unseen test month

| Model | ROC AUC (exact) | ROC AUC (`ML.EVALUATE`) | Log loss |
|---|---|---|---|
| **Boosted tree** | **0.892** | 0.892 | 0.380 |
| Logistic regression | 0.880 | 0.880 | 0.692 |
| Baseline: deepest funnel step reached | 0.849 | – | – |
| Baseline: recency only | 0.654 | – | – |

- **AUC calculation.** The exact AUC uses a rank-based (Mann–Whitney) calculation in SQL with ties averaged, and it matches `ML.EVALUATE`.
- **Lift over the baseline.** The boosted tree adds about 4 AUC points over a simple rule: "rank users by the deepest funnel step they reached." That rule is already strong, and the honest comparison is against it, not against random.
- **The test month is harder than training.** January's purchase rate (0.21%) is less than half of December's (0.58%), so the model generalises across a seasonal shift.
- **Ranking is useful.** The top 10% of users by score buy at **6.9×** the average rate and contain **69% of next-month buyers**. The top 20% contain 84%.
- **Thresholded precision is low.** At the default threshold, precision is only 1.4% (recall 72%), which is expected with a 0.2% base rate. The model is meant for ranking and targeting, not yes/no prediction.
- **What the model relies on.** Page views and engaged time carry the most gain, followed by item views, recency and sessions. Past purchases and add-to-carts carry little gain, because few users did them in the feature month and engagement already captures most of that signal.

![Model AUC vs baselines](images/propensity_auc.png)
![Lift by decile](images/propensity_lift.png)
![Feature importance](images/propensity_feature_importance.png)

## Questions answered (`sql/queries.sql`)

| Query | Question |
|---|---|
| `dataset_overview` | How many users, sessions, purchases and how much revenue are in the sample? |
| `funnel_users` | How many users ever reach each step (session → view item → cart → checkout → shipping → payment → purchase)? |
| `funnel_sequential` | Same funnel, but **strictly ordered** by event timestamp per user. Where is the biggest drop-off? |
| `funnel_by_device` | Do desktop, mobile and tablet users convert differently? |
| `funnel_by_channel` | Which traffic medium brings buyers rather than browsers? |
| `weekly_conversion` | How did conversion move through the holiday season? |
| `item_view_to_purchase` | Which products are looked at but not bought? |

Full result tables: [`results/RESULTS.md`](results/RESULTS.md), with CSVs in `results/`.

## SQL techniques used

- **Wildcard tables** (`events_*`, `_TABLE_SUFFIX`) to query 92 daily export tables at once
- **`UNNEST`** on GA4's nested `event_params` (session IDs, engagement time) and `items` (products)
- **Conditional aggregation** (`COUNTIF`, `MIN(IF(...))`, `MAX(IF(...))`) to pivot events into one row per user
- **Window functions** (`LAG`, `FIRST_VALUE`, `RANK`, `NTILE`) for step conversion, lift deciles and the exact AUC
- **Open vs closed funnels**: users who ever did a step vs users who did every step in order
- **BigQuery ML**: `CREATE MODEL`, `ML.EVALUATE`, `ML.PREDICT`, `ML.FEATURE_IMPORTANCE`, with a script-level `DECLARE` to build train and test snapshots from one query

## Data caveats

- **The data is obfuscated by Google.** Some values are replaced with placeholders such as `<Other>` or `(data deleted)`, so treat absolute numbers as illustrative.
- **Category labels don't match across events.** View events carry path-style categories (`Home/Apparel/...`) while purchase events carry flat ones (`Apparel`). That's why product analysis groups by item name rather than category.
- **Device totals overlap.** Users on more than one device appear in each device's count, so the device totals add up to more than the number of unique users.

## Run it

1. Open the [BigQuery sandbox](https://console.cloud.google.com/bigquery). It's free and needs no credit card. Create a project.
2. Paste any block from `sql/queries.sql` into the console. Or replace `YOUR_PROJECT` in `sql/bqml_propensity.sql` and run the whole file as one script (about 20 minutes, mostly boosted-tree training).
3. Or run from Python:

```bash
pip install -r requirements.txt
gcloud auth application-default login
python run_queries.py --project YOUR_GCP_PROJECT_ID   # funnel queries -> results/*.csv, charts
python run_queries.py --from-csv                     # redraw charts from the saved CSVs
```

**Tools:** Google BigQuery, Standard SQL, BigQuery ML, Python, pandas, matplotlib
