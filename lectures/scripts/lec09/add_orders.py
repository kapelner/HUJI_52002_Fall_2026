#!/usr/bin/env python3
"""Lecture 9 demo: pretend to be the shop's website and keep inserting new orders.

Each new order is a copy of a random real order (same country, products, prices and
quantities) with a new invoice number 'S000001', 'S000002', ... and the current time.
One order in ten comes from a brand-new customer. So three tables grow:
customers, invoices and invoice_lines, at about 10 rows per second.

  python3 add_orders.py              # run until you press Ctrl-C
  python3 add_orders.py 30           # run for 30 seconds
  python3 add_orders.py --cleanup    # delete every synthetic row again

Needs the retail database of Lab 7 and the psycopg package.
"""
import os
import random
import sys
import time

import psycopg

ROWS_PER_SECOND = 10
FIRST_NEW_CUSTOMER = 100000        # the real customer ids stop at 18287

conn = psycopg.connect("dbname=" + os.environ.get("PGDATABASE", "retail"))

if "--cleanup" in sys.argv:
    with conn.transaction():
        n_lines = conn.execute("DELETE FROM invoice_lines WHERE invoice_no LIKE 'S%'").rowcount
        n_invoices = conn.execute("DELETE FROM invoices WHERE invoice_no LIKE 'S%'").rowcount
        n_customers = conn.execute("DELETE FROM customers WHERE id >= %s", (FIRST_NEW_CUSTOMER,)).rowcount
    print(f"deleted {n_customers} customers, {n_invoices} invoices and {n_lines} invoice_lines")
    sys.exit()

seconds = float(sys.argv[1]) if len(sys.argv) > 1 else float("inf")

# The real orders we copy from: not a cancellation, a known customer, at most 8 lines
# (so that one order is at most 10 rows).
templates = [row[0] for row in conn.execute("""
    SELECT i.invoice_no
      FROM invoices AS i
      JOIN invoice_lines AS l ON l.invoice_no = i.invoice_no
      WHERE i.invoice_no NOT LIKE 'C%' AND i.invoice_no NOT LIKE 'S%'
        AND i.customer_id IS NOT NULL
      GROUP BY i.invoice_no
      HAVING count(*) <= 8
""")]

# Continue the numbering where an earlier run stopped.
next_invoice = conn.execute(
    "SELECT coalesce(max(substr(invoice_no, 2)::integer), 0) + 1 FROM invoices WHERE invoice_no LIKE 'S%'"
).fetchone()[0]
next_customer = conn.execute(
    "SELECT greatest(max(id), %s) + 1 FROM customers", (FIRST_NEW_CUSTOMER - 1,)
).fetchone()[0]
conn.commit()

print(f"copying from {len(templates)} real orders, about {ROWS_PER_SECOND} rows per second (Ctrl-C to stop)")
start = time.time()
total_rows = 0
try:
    while time.time() - start < seconds:
        template = random.choice(templates)
        invoice_no = f"S{next_invoice:06d}"
        new_customer = next_customer if random.random() < 0.10 else None
        with conn.transaction():                       # one order = one transaction
            if new_customer is not None:
                conn.execute("INSERT INTO customers (id) VALUES (%s)", (new_customer,))
            conn.execute("""
                INSERT INTO invoices (invoice_no, invoice_date, customer_id, country)
                  SELECT %s, now(), coalesce(%s, customer_id), country
                    FROM invoices
                    WHERE invoice_no = %s
            """, (invoice_no, new_customer, template))
            n_lines = conn.execute("""
                INSERT INTO invoice_lines (invoice_no, product_id, unit_price, quantity)
                  SELECT %s, product_id, unit_price, quantity
                    FROM invoice_lines
                    WHERE invoice_no = %s
            """, (invoice_no, template)).rowcount
        rows = 1 + n_lines + (new_customer is not None)
        total_rows += rows
        next_invoice += 1
        next_customer += new_customer is not None
        print(f"{time.strftime('%H:%M:%S')}  {invoice_no}: 1 invoice + {n_lines} line{'s' if n_lines != 1 else ''}"
              + (" + 1 new customer" if new_customer is not None else "")
              + f"   ({total_rows} rows so far)")
        time.sleep(rows / ROWS_PER_SECOND)
except KeyboardInterrupt:
    pass
print(f"\nstopped: {total_rows} rows in {time.time() - start:.0f} seconds")
conn.close()
