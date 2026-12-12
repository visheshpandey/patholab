"""Show long lists one page at a time (LIMIT / OFFSET in MySQL)."""
import re

from flask import request

from db import query

PER_PAGE = {"min": 1, "max": 300, "default": 10}   # rows per page


def rows_per_page():
    per = request.args.get("per", PER_PAGE["default"], type=int)
    return min(max(per, PER_PAGE["min"]), PER_PAGE["max"])


def page_info(param, total):
    """Which rows the current page shows. The page number is read from ?<param>=."""
    per = rows_per_page()
    pages = max(1, -(-total // per))
    page = min(max(1, request.args.get(param, 1, type=int)), pages)
    offset = (page - 1) * per
    return {"param": param, "page": page, "pages": pages, "total": total, "per": per, "smallest": PER_PAGE["default"],
            "offset": offset, "first": offset + 1 if total else 0, "last": min(offset + per, total)}


def paginate(sql, params=(), param="page"):
    """Run a SELECT for one page only. Returns (rows, page info).

    A query that already ends in LIMIT (such as a "top 5") is run as it is.
    """
    sql = sql.strip().rstrip(";")
    params = tuple(params)
    if re.search(r"\bLIMIT\s+\d+$", sql, re.I):
        return query(sql, params), None
    total = query(f"SELECT COUNT(*) AS n FROM ({sql}) AS counted", params, one=True)["n"]
    info = page_info(param, total)
    return query(f"{sql}\nLIMIT %s OFFSET %s", params + (info["per"], info["offset"])), info
