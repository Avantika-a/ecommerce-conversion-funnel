"""Run the funnel queries on BigQuery, save CSVs, draw charts and write results/RESULTS.md.

Setup (once):
    pip install -r requirements.txt
    gcloud auth application-default login       # or set GOOGLE_APPLICATION_CREDENTIALS
Run:
    python run_queries.py --project YOUR_GCP_PROJECT_ID

The GA4 sample is a public dataset; queries are billed to your project but stay far inside
BigQuery's free tier (1 TB of queries a month). The BigQuery sandbox works without a credit card.
"""
import argparse
import re
from pathlib import Path

import pandas as pd

from src.viz_style import plt, SERIES, BLUE_RAMP, INK_2, finish

ROOT = Path(__file__).parent
RES, IMG = ROOT / "results", ROOT / "images"


def load_named_queries(path):
    parts = re.split(r"^-- name:\s*(\w+)\s*$", Path(path).read_text(encoding="utf8"), flags=re.M)
    return {parts[i]: parts[i + 1].strip().rstrip(";") for i in range(1, len(parts), 2)}


def run(project):
    from google.cloud import bigquery

    client = bigquery.Client(project=project)
    RES.mkdir(exist_ok=True)
    out = {}
    for name, sql in load_named_queries(ROOT / "sql" / "queries.sql").items():
        job = client.query(sql)
        df = job.result().to_dataframe()
        df.to_csv(RES / f"{name}.csv", index=False)
        out[name] = df
        print(f"{name}: {len(df)} rows, {job.total_bytes_processed / 1e9:.2f} GB scanned")
    return out


def load_saved():
    return {p.stem: pd.read_csv(p) for p in RES.glob("*.csv")}


def charts(r):
    IMG.mkdir(exist_ok=True)
    # Sequential funnel: ordinal blue ramp (darker = deeper in the funnel)
    f = r["funnel_sequential"]
    fig, ax = plt.subplots(figsize=(9, 3.8))
    colors = BLUE_RAMP[2:2 + len(f)]
    ax.barh(f["step_name"][::-1], f["users"][::-1], color=colors[::-1], height=0.6)
    for y, (_, row) in enumerate(f[::-1].iterrows()):
        label = f" {row.users:,.0f}" + ("" if pd.isna(row.pct_from_previous_step) else f"  ({row.pct_from_previous_step:.1f}% of previous)")
        ax.text(row.users, y, label, va="center", fontsize=9, color=INK_2)
    ax.grid(axis="y", visible=False)
    ax.grid(axis="x", visible=True)
    ax.set_xlim(0, f["users"].max() * 1.45)
    ax.set_xlabel("Users")
    ax.set_title("Sequential purchase funnel, Google Merchandise Store (Nov 2020 - Jan 2021)")
    finish(fig, IMG / "funnel_sequential.png", "A user counts at a step only after completing every earlier step, in order.")

    # Device conversion
    d = r["funnel_by_device"]
    fig, ax = plt.subplots(figsize=(7, 3.2))
    ax.bar(d["device"], d["user_conversion_pct"], color=SERIES[0], width=0.5)
    for x, v in enumerate(d["user_conversion_pct"]):
        ax.text(x, v, f"{v:.2f}%", ha="center", va="bottom", fontsize=9)
    ax.set_ylabel("Users who purchased (%)")
    ax.set_title("Purchase conversion by device")
    finish(fig, IMG / "conversion_by_device.png")

    # Weekly conversion
    w = r["weekly_conversion"]
    w["week"] = pd.to_datetime(w["week"])
    fig, ax = plt.subplots(figsize=(9, 3.4))
    ax.plot(w["week"], w["user_conversion_pct"], color=SERIES[0], marker="o", markersize=4)
    ax.set_ylim(0, w["user_conversion_pct"].max() * 1.25)
    ax.set_ylabel("Users who purchased (%)")
    ax.set_title("Weekly user conversion rate")
    fig.autofmt_xdate()
    finish(fig, IMG / "weekly_conversion.png", "Partial first and last weeks are included.")

    # Products: viewed vs bought
    if "item_view_to_purchase" in r:
        it = r["item_view_to_purchase"].sort_values("viewers")
        fig, ax = plt.subplots(figsize=(9, 5))
        y = range(len(it))
        ax.barh([i + 0.2 for i in y], it["viewers"], height=0.38, color=BLUE_RAMP[1], label="Viewed")
        ax.barh([i - 0.2 for i in y], it["buyers"], height=0.38, color=BLUE_RAMP[6], label="Bought")
        ax.set_yticks(list(y), it["item_name"], fontsize=8)
        for i, (_, row) in enumerate(it.iterrows()):
            ax.text(row.viewers, i + 0.2, f" {row.view_to_buy_pct:.1f}% buy", va="center", fontsize=8, color=INK_2)
        ax.set_xlim(0, it["viewers"].max() * 1.25)
        ax.grid(axis="y", visible=False)
        ax.grid(axis="x", visible=True)
        ax.set_xlabel("Users")
        ax.legend(loc="lower right", frameon=False)
        ax.set_title("Most-viewed products: users who viewed vs bought")
        finish(fig, IMG / "item_view_to_purchase.png")

    # Propensity model: AUC vs baselines, lift by decile, feature importance
    if "propensity_auc_exact" in r:
        a = r["propensity_auc_exact"].sort_values("auc_exact")
        fig, ax = plt.subplots(figsize=(8, 3))
        colors = [SERIES[0] if m in ("boosted_tree", "logistic_regression") else "#b4b4b4" for m in a["model"]]
        ax.barh(a["model"].str.replace("_", " "), a["auc_exact"], color=colors, height=0.55)
        for i, v in enumerate(a["auc_exact"]):
            ax.text(v, i, f" {v:.3f}", va="center", fontsize=9, color=INK_2)
        ax.axvline(0.5, color=INK_2, lw=0.8, ls=":")
        ax.set_xlim(0.4, 1.0)
        ax.grid(axis="y", visible=False)
        ax.grid(axis="x", visible=True)
        ax.set_xlabel("ROC AUC on unseen month (Dec behaviour -> Jan purchase)")
        ax.set_title("Next-month purchase propensity: models vs simple baselines")
        finish(fig, IMG / "propensity_auc.png", "Exact rank-based AUC on the test month; dotted line = random.")
    if "propensity_lift" in r:
        l = r["propensity_lift"]
        fig, ax = plt.subplots(figsize=(8, 3.2))
        ax.bar(l["decile"].astype(str), l["lift"], color=SERIES[0], width=0.6)
        for x, v in enumerate(l["lift"]):
            ax.text(x, v, f"{v:.1f}x", ha="center", va="bottom", fontsize=8)
        ax.axhline(1, color=INK_2, lw=0.8, ls=":")
        ax.set_xlabel("Score decile (1 = highest predicted propensity)")
        ax.set_ylabel("Lift over average")
        ax.set_title("Boosted-tree lift by score decile, test month")
        finish(fig, IMG / "propensity_lift.png")
    if "propensity_feature_importance" in r:
        fi = r["propensity_feature_importance"].sort_values("importance_gain")
        fig, ax = plt.subplots(figsize=(8, 4))
        ax.barh(fi["feature"], fi["importance_gain"], color=SERIES[0], height=0.6)
        ax.grid(axis="y", visible=False)
        ax.grid(axis="x", visible=True)
        ax.set_xlabel("Total gain")
        ax.set_title("Boosted-tree feature importance")
        finish(fig, IMG / "propensity_feature_importance.png")


def write_markdown(r):
    lines = ["# Query results\n", "Generated by `run_queries.py` from BigQuery.\n"]
    for name, df in r.items():
        lines += [f"\n## {name}\n", df.to_markdown(index=False), ""]
    (RES / "RESULTS.md").write_text("\n".join(lines), encoding="utf8")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--project", help="GCP project ID to bill queries to")
    ap.add_argument("--from-csv", action="store_true", help="skip BigQuery; redraw charts from results/*.csv")
    a = ap.parse_args()
    if not a.from_csv and not a.project:
        ap.error("pass --project YOUR_GCP_PROJECT_ID (or --from-csv)")
    res = load_saved() if a.from_csv else run(a.project)
    charts(res)
    write_markdown(res)
    print("Charts in images/, tables in results/RESULTS.md")
