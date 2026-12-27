# Fit ONE model in a fresh process, so that its peak RAM can be measured from outside:
#   /usr/bin/time -f "%M KB peak" python3 fit_once.py <none|rf|xgb> <n>
# "none" only simulates the data: the baseline to subtract. Same data and settings as the demo of Lecture 10.
import sys, time
import numpy as np
import xgboost as xgb
from sklearn.ensemble import RandomForestRegressor

method, n, threads, B, p = sys.argv[1], int(sys.argv[2]), 4, 300, 20
rng = np.random.default_rng(52002)
X = rng.random((n, p))
y = 10 * np.sin(np.pi * X[:, 0] * X[:, 1]) + 20 * (X[:, 2] - 0.5)**2 + 10 * X[:, 3] * (X[:, 4] > 0.5) + rng.standard_normal(n)
start = time.perf_counter()
if method == "rf":
    g = RandomForestRegressor(n_estimators=B, n_jobs=threads, random_state=1, max_features="sqrt", min_samples_split=6).fit(X, y)
elif method == "xgb":
    g = xgb.train({"objective": "reg:squarederror", "tree_method": "hist", "max_depth": 6, "learning_rate": 0.1,
                   "nthread": threads}, xgb.DMatrix(X, label=y, nthread=threads), num_boost_round=B)
print(f"Python {method} n={n} seconds={time.perf_counter() - start:.1f}", flush=True)
