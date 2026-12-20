# Lecture 9 demo: fit the order_model regression in two ways and record the time and
# the memory of each. Run it again and again while new orders arrive:
#   batch:     import ALL rows into R and compute b from scratch
#   streaming: load the X'X and X'y that the previous run saved, read only the rows
#              that arrived since then, add them to the sums and compute b
# The first run has no saved sums, so its streaming part reads every row too.
#
#   Rscript ols_batch_vs_stream.R            # run it, wait, run it again, ...
#   Rscript ols_batch_vs_stream.R --reset    # forget the saved sums and start over
#
# The sums are saved in the file /tmp/ols_stream_state.rds, so it does not matter which
# folder you run the script from.
# "Memory" is the size of the R objects each method holds at the same time.
# Needs the retail database of Lab 7 with the view order_model of Lecture 9, and the
# DBI and RPostgres packages.
library(DBI)

state_file <- "/tmp/ols_stream_state.rds"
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
chunk_size <- 1000

# invoice_no is the id of a row of order_model, and new orders get larger ones. So each run
# saves the largest invoice_no it has seen, and the next run pulls only the rows above it.
sql_all <- "SELECT is_uk, n_products, is_sunday, is_q4, log_order_value FROM order_model"
sql_new <- "SELECT invoice_no, is_uk, n_products, is_sunday, is_q4, log_order_value
              FROM order_model
              WHERE invoice_no > $1"

# memory = the size in MB of the R objects a method has to hold at the same time
mb <- function(...) sum(sapply(list(...), object.size)) / 1024^2

# New orders keep arriving while this script runs. Inside this transaction every query
# sees the tables as they were at the first query, so both fits use exactly the same rows.
dbBegin(con)
invisible(dbExecute(con, "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"))

## 1. batch: all the rows in memory at once, everything computed from scratch
time_batch <- system.time({
  d <- dbGetQuery(con, sql_all)
  X <- cbind(1, as.matrix(d[, features]))
  y <- d$log_order_value
  b_batch <- solve(crossprod(X), crossprod(X, y))
})["elapsed"]
mem_batch <- mb(d, X, y)                               # the whole table, twice: d and X
n_all <- nrow(d)
rm(d, X, y)

## 2. streaming: the saved sums, plus only the rows that arrived since the last run
mem_stream <- 0
time_stream <- system.time({
  state <- if (file.exists(state_file)) readRDS(state_file) else NULL
  if (is.null(state) || state$n > n_all) {             # no earlier run (or rows were deleted)
    state <- list(XtX = matrix(0, p0, p0), Xty = matrix(0, p0, 1), n = 0,
                  last_id = "", saved_at = "never")       # every invoice_no is > ""
  }
  XtX <- state$XtX
  Xty <- state$Xty
  last_id <- state$last_id
  m <- 0
  res <- dbSendQuery(con, sql_new, params = list(state$last_id))
  while (!dbHasCompleted(res)) {
    chunk <- dbFetch(res, n = chunk_size)
    if (nrow(chunk) == 0) next
    X_k <- cbind(1, as.matrix(chunk[, features]))
    XtX <- XtX + crossprod(X_k)                        # add the new rows to the old sums
    Xty <- Xty + crossprod(X_k, chunk$log_order_value)
    m <- m + nrow(chunk)
    last_id <- max(last_id, chunk$invoice_no)
    mem_stream <- max(mem_stream, mb(chunk, X_k, XtX, Xty))
  }
  dbClearResult(res)
  b_stream <- solve(XtX, Xty)
})["elapsed"]
mem_stream <- max(mem_stream, mb(XtX, Xty))            # if no row arrived: just the two sums

dbCommit(con)
dbDisconnect(con)

cat("previous run:", state$saved_at, "with n =", state$n, "rows, the last one", ifelse(state$last_id == "", "none", state$last_id), "\n")
cat("since then m =", m, "new rows arrived, so now n + m =", state$n + m, "\n")
cat("the two b's are the same:", isTRUE(all.equal(c(b_batch), c(b_stream))), "\n\n")
print(data.frame(method    = c("batch", "streaming"),
                 rows_read = c(n_all, m),
                 seconds   = round(c(time_batch, time_stream), 2),
                 MB_held   = round(c(mem_batch, mem_stream), 3)),
      row.names = FALSE)

# save the sums for the next run
saveRDS(list(XtX = XtX, Xty = Xty, n = state$n + m, last_id = last_id,
             saved_at = format(Sys.time(), "%H:%M:%S")), state_file)
