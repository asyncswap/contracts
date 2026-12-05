# Audit

- [PRE_AUDIT_12_05_26.md](PRE_AUDIT_12_05_26.md): 2026-12-05 pre-audit by Georgi Trachev at `b7ab5daf`
  ([report](PRE_AUDIT_TRACHEV_12_05_26.pdf)). 1 Critical, 2 Low and 1 Informational finding, all fixed. It is a
  preliminary review, not audit approval.
- [AUDIT_SCOPE_12_05_26.md](AUDIT_SCOPE_12_05_26.md): current scope, frozen at `src/` tree
  `e1ae189fa5e4ffc5dce62e33776c112757f5d5ba` (#114). Adds flash fills, Dutch auctions, multi-asset pools and the
  pre-audit fixes.
- [AUDIT_SCOPE_11_05_26.md](AUDIT_SCOPE_11_05_26.md): prior freeze at `c9372ff9577ba3950fa321090a7bfb559fc964a4`.
  Includes the outer tick bitmap, linked exact-price updates, funded fee top-ups and supporting deployment review.
- [2026-11-03 scope](https://github.com/asyncswap/contracts/blob/c9372ff/audit/AUDIT_SCOPE_11_03_26.md): prior freeze at `2739d6c`.

Historical reports and validation records remain at
[`2739d6c/audit/`](https://github.com/asyncswap/contracts/tree/2739d6c/audit).
The current scope carries forward their findings and dispositions. It is a review specification, not audit approval.

Audits of the earlier design live in
[asyncswap/protocol](https://github.com/asyncswap/protocol/tree/dev/audits).
