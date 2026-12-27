# Fit ONE model in a fresh process, so that its peak RAM can be measured from outside:
#   /usr/bin/time -f "%M KB peak" Rscript fit_once.R <none|rf|xgb> <n>
# "none" only simulates the data: the baseline to subtract. Same data and settings as the demo of Lecture 11.
suppressMessages({library(ranger); library(xgboost)})
args <- commandArgs(trailingOnly = TRUE)
method <- args[1]; n <- as.numeric(args[2]); threads <- 4; B <- 300; p <- 20
set.seed(52002)
X <- matrix(runif(n * p), nrow = n, dimnames = list(NULL, paste0("x", 1:p)))
y <- 10 * sin(pi * X[, 1] * X[, 2]) + 20 * (X[, 3] - 0.5)^2 + 10 * X[, 4] * (X[, 5] > 0.5) + rnorm(n)
seconds <- system.time({
  if (method == "rf") g <- ranger(x = X, y = y, num.trees = B, num.threads = threads, verbose = FALSE)
  if (method == "xgb") g <- xgb.train(list(objective = "reg:squarederror", tree_method = "hist", max_depth = 6,
                                           learning_rate = 0.1, nthread = threads),
                                      data = xgb.DMatrix(X, label = y, nthread = threads), nrounds = B)
})[["elapsed"]]
cat(sprintf("R %s n=%.0f seconds=%.1f\n", method, n, seconds))
