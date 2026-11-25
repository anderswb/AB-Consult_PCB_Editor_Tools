# Test Fixtures

All contents under `tests/fixtures/` (except this `README.md`) — including board directories, `*.brd` binaries, `pnp_overrides.json`, and `reference/` outputs — are intentionally excluded by `.gitignore` so proprietary board names and placement data are never committed.

## Running Tests

- **Unit, comparator, and wiring tests (no `.brd` or Allegro license required):**
  ```powershell
  python tests/run_batch_tests.py --unit-only
  ```

- **Full live headless Allegro 23.1 fixture suite:**
  Place a local fixture folder at `tests/fixtures/<case_name>/` containing `<board>.brd`, `reference/`, and optional `pnp_overrides.json` (already ignored by Git), then run:
  ```powershell
  python tests/run_batch_tests.py --timeout 180
  ```
