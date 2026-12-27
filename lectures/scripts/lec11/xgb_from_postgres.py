# XGBoost on the first n rows of the Postgres table `big` (see big_table.sql), in a fresh process:
#   python3 xgb_from_postgres.py <none|frame|stream> <n>
#   none   = only the packages and the connection: the baseline to subtract
#   frame  = pull the whole table into a data frame, then hand it to XGBoost
#   stream = never hold the table: XGBoost reads it from Postgres one batch at a time
import resource, sys, time
import numpy as np
import pandas as pd
import xgboost as xgb
import adbc_driver_postgresql.dbapi as adbc

method, n, threads, B = sys.argv[1], int(sys.argv[2]), 4, 300
features = [f"x{j}" for j in range(1, 21)]
sql = f"SELECT y, {', '.join(features)} FROM big WHERE id <= {n} ORDER BY id"


class PostgresBatches(xgb.DataIter):
    """Hands the rows of a query to XGBoost one batch at a time."""
    def __init__(self, conn, sql):
        self.conn, self.sql, self.cur, self.passes = conn, sql, None, 0
        super().__init__()

    def reset(self):                       # XGBoost calls this before every pass over the data: run the query again
        if self.cur is not None:
            self.cur.close()
        self.cur = self.conn.cursor()
        self.cur.execute(self.sql)
        self.batches = self.cur.fetch_record_batch()       # a reader: nothing is loaded yet
        self.passes += 1

    def next(self, input_data):            # hand over one batch; False means there are no more
        for batch in self.batches:
            if batch.num_rows > 0:
                a = np.column_stack([col.to_numpy() for col in batch.columns]).astype(np.float32)
                input_data(data=a[:, 1:], label=a[:, 0])
                return True
        return False


conn = adbc.connect("postgresql:///lec11?host=/var/run/postgresql")
with conn.cursor() as cur:                 # all passes must see the same rows, even if someone inserts meanwhile
    cur.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

if method != "none":
    start = time.perf_counter()
    if method == "frame":
        with conn.cursor() as cur:
            cur.execute(sql)
            df = cur.fetch_arrow_table().to_pandas()
        d, passes = xgb.QuantileDMatrix(df[features], label=df["y"], nthread=threads), 1
    else:
        batches = PostgresBatches(conn, sql)
        d = xgb.QuantileDMatrix(batches, nthread=threads)
        passes = batches.passes
    load = time.perf_counter() - start
    g = xgb.train({"objective": "reg:squarederror", "tree_method": "hist", "max_depth": 6, "learning_rate": 0.1,
                   "nthread": threads}, d, num_boost_round=B)
    fit = time.perf_counter() - start - load
peak_MB = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024        # Linux reports KB (a Mac reports bytes)

if method == "none":
    print(f"{method:6} n={n:>10,} peak_MB={peak_MB:.0f}")
else:                                      # held-out error, on fresh rows
    rng = np.random.default_rng(1)
    X = rng.random((20_000, 20))
    y = 10 * np.sin(np.pi * X[:, 0] * X[:, 1]) + 20 * (X[:, 2] - 0.5)**2 + 10 * X[:, 3] * (X[:, 4] > 0.5) + rng.standard_normal(20_000)
    y_hat = g.predict(xgb.DMatrix(pd.DataFrame(X, columns=features) if method == "frame" else X))
    print(f"{method:6} n={n:>10,} peak_MB={peak_MB:.0f} rows={d.num_row():,} passes={passes} "
          f"load_s={load:.1f} fit_s={fit:.1f} rmse={np.sqrt(np.mean((y - y_hat)**2)):.3f}")
conn.close()
