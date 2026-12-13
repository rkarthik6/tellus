"""Offline reconciliation helper; no posting, payout or provider calls."""
def reconcile(expected: dict[str, int], actual: dict[str, int]) -> list[dict]:
    for source in (expected, actual):
        for key, value in source.items():
            if not isinstance(key, str) or not key.strip() or type(value) is not int or not 0 <= value <= 2**63-1:
                raise ValueError("invalid reference or minor-unit amount")
    return [{"reference": k, "expected_minor": expected.get(k), "actual_minor": actual.get(k),
             "status": "UNEXPECTED" if k not in expected else "MISSING" if k not in actual else "MATCHED" if expected[k] == actual[k] else "MISMATCH"}
            for k in sorted(expected.keys() | actual.keys())]
