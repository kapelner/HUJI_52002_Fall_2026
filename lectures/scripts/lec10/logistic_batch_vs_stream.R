# Lecture 10 demo: fit the big_order_model logistic regression in two ways and record the
# time and the memory of each. Run it again and again while new orders arrive:
#   batch:     import ALL rows into R and fit from scratch with glm
#   streaming: load the b and H that the previous run saved, read only the rows that
#              arrived since then, and update b and H with the Taylor method
# The first run has no saved b and H, so its streaming part reads every row too.
#
#   Rscript logistic_batch_vs_stream.R            # run it, wait, run it again, ...
#   Rscript logistic_batch_vs_stream.R --reset    # forget the saved b and H and start over
#
# b and H are saved in the file /tmp/logistic_stream_state.rds, so it does not matter
# which folder you run the script from.
# "Memory" is the size of the R objects each method holds at the same time.
# Needs the retail database of Lab 7 with the view big_order_model of Lecture 10, and
# the DBI and RPostgres packages.
library(DBI)

state_file <- "/tmp/logistic_stream_state.rds"
if ("--reset" %in% commandArgs(trailingOnly = TRUE)) {
  unlink(state_file)
  cat("deleted", state_file, "\n")
  quit(save = "no")
}

# bigint = "numeric": count() gives a Postgres bigint, which R would otherwise read as
# a 64-bit integer that matrix algebra cannot use
con <- dbConnect(RPostgres::Postgres(), dbname = Sys.getenv("PGDATABASE", "retail"), bigint = "numeric")

features <- c("is_uk", "n_products", "is_sunday", "is_q4")
p0 <- length(features) + 1
chunk_size <- 5000
epsilon <- 1e-8                                        # the tolerance of Newton's method

# invoice_no is the id of a row of big_order_model, and new orders get larger ones. So each
# run saves the largest invoice_no it has seen, and the next run pulls only the rows above it.
sql_all <- "SELECT is_uk, n_products, is_sunday, is_q4, is_big FROM big_order_model"
sql_new <- "SELECT invoice_no, is_uk, n_products, is_sunday, is_q4, is_big
              FROM big_order_model
              WHERE invoice_no > $1"

# memory = the size in MB of the R objects a method has to hold at the same time
mb <- function(...) sum(sapply(list(...), object.size)) / 1024^2

# The Taylor update of Lecture 10. It gets the summary of the old rows (b_old and H_old)
# and the new rows (X_k and y_k) and returns the new summary. It never sees an old row.
update_with_chunk <- function(b_old, H_old, X_k, y_k) {
  w <- b_old                                           # start the search at the old estimate
  for (iter in 1:50) {
    pr_k <- 1 / (1 + exp(-(X_k %*% w)))                # probabilities of the new rows at this w
    d_k  <- crossprod(X_k, y_k - pr_k)                 # first derivative of the new rows
    H_k <- -crossprod(X_k, X_k * c(pr_k * (1 - pr_k))) # H_new(w)
    step <- -solve(H_old + H_k, H_old %*% (w - b_old) + d_k)
    w <- w + step                                      # the Newton step
    if (max(abs(step)) < epsilon) break                # converged
  }
  pr_k <- 1 / (1 + exp(-(X_k %*% w)))
  H_k <- -crossprod(X_k, X_k * c(pr_k * (1 - pr_k)))   # H_new at the new estimate
  list(b = w, H = H_old + H_k, newton_steps = iter)
}

# New orders keep arriving while this script runs. Inside this transaction every query
# sees the tables as they were at the first query, so both fits use exactly the same rows.
dbBegin(con)
invisible(dbExecute(con, "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"))

## 1. batch: all the rows in memory at once, everything computed from scratch
time_batch <- system.time({
  d <- dbGetQuery(con, sql_all)
  fit <- glm(is_big ~ is_uk + n_products + is_sunday + is_q4, family = binomial, data = d)
  b_batch <- coef(fit)
})["elapsed"]
mem_batch <- mb(d, fit)                                # the whole table, and glm's copies of it
n_all <- nrow(d)
passes_batch <- fit$iter                               # glm's Newton steps: each reads all rows
rm(d, fit)

## 2. streaming: the saved b and H, plus only the rows that arrived since the last run
mem_stream <- 0
time_stream <- system.time({
  state <- if (file.exists(state_file)) readRDS(state_file) else NULL
  if (is.null(state) || state$n > n_all) {             # no earlier run (or rows were deleted)
    state <- list(b = matrix(0, p0, 1), H = matrix(0, p0, p0), n = 0,
                  last_id = "", saved_at = "never")    # every invoice_no is > ""
  }
  b <- state$b
  H <- state$H
  last_id <- state$last_id
  m <- 0
  newton_steps <- 0
  res <- dbSendQuery(con, sql_new, params = list(state$last_id))
  while (!dbHasCompleted(res)) {
    chunk <- dbFetch(res, n = chunk_size)
    if (nrow(chunk) == 0) next
    X_k <- cbind(1, as.matrix(chunk[, features]))
    s <- update_with_chunk(b, H, X_k, chunk$is_big)    # update the old b and H with the new rows
    b <- s$b
    H <- s$H
    m <- m + nrow(chunk)
    newton_steps <- max(newton_steps, s$newton_steps)
    last_id <- max(last_id, chunk$invoice_no)
    mem_stream <- max(mem_stream, mb(chunk, X_k, b, H))
  }
  dbClearResult(res)
  b_stream <- b
})["elapsed"]
mem_stream <- max(mem_stream, mb(b, H))                # if no row arrived: just b and H

dbCommit(con)
dbDisconnect(con)

se <- sqrt(diag(solve(-H)))                            # the standard errors, from H alone
cat("previous run:", state$saved_at, "with n =", state$n, "rows, the last one", ifelse(state$last_id == "", "none", state$last_id), "\n")
cat("since then m =", m, "new rows arrived, so now n + m =", state$n + m, "\n\n")
print(data.frame(b_batch = round(b_batch, 5), b_streaming = round(c(b_stream), 5),
                 difference = round(c(b_stream) - b_batch, 5), std_error = round(se, 5),
                 row.names = c("(Intercept)", features)))
cat("\nthe largest difference between the two b's is", signif(max(abs(c(b_stream) - b_batch) / se), 2),
    "standard errors\n\n")
print(data.frame(method       = c("batch", "streaming"),
                 rows_read    = c(n_all, m),
                 newton_steps = c(passes_batch, newton_steps),
                 seconds      = round(c(time_batch, time_stream), 2),
                 MB_held      = round(c(mem_batch, mem_stream), 3)),
      row.names = FALSE)

# save b and H for the next run
saveRDS(list(b = b, H = H, n = state$n + m, last_id = last_id,
             saved_at = format(Sys.time(), "%H:%M:%S")), state_file)
