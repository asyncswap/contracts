# Audit

- [AUDIT_SCOPE.md](AUDIT_SCOPE.md): the audit scope, frozen at `15609717090757d17a71119072dbe3a6999a3195` (#114). It
  lists the known issues and the status of every previous finding. It is a review specification, not audit approval.
  When the code is re-frozen, update this file; earlier versions are in git history.

## Reports

| Report | Reviewed | Result |
|---|---|---|
| [Pre-audit, Georgi Trachev](PRE_AUDIT_12_05_26.md) ([PDF](PRE_AUDIT_TRACHEV_12_05_26.pdf)), 2026-12-05 | `b7ab5daf` | 1 Critical, 2 Low, 1 Informational: L-01 mitigated, the rest fixed. A preliminary review, not audit approval |
| [Nethermind AuditAgent 2](auditagent_report_2_e73aa801-4ee2-4796-9bf6-5ee08d526d36.md), 2026-10-23 | `961879f2` | 3 findings, all fixed ([status](auditagent_report_2_status.md)) |
| [Nethermind AuditAgent 1](auditagent_report_1_ae602e60-d592-45ec-92ef-891968f087f0.md), 2026-10-22 | `e04668ec` | 12 findings: all fixed except 8, acknowledged ([status](auditagent_report_1_status.md)) |
| [Lee, 33 Labs](lee-audit.md), 2026-05-08 | Earlier design ([asyncswap/protocol](https://github.com/asyncswap/protocol)) | 1 Critical, 4 High, 3 Low, 1 Informational: all fixed except L-01, which works as intended |

Other reviews (Formal Mind, LSP, Pashov) and validation records are at
[`2739d6c/audit/`](https://github.com/asyncswap/contracts/tree/2739d6c/audit). Other reviews of the earlier design
are in [asyncswap/protocol](https://github.com/asyncswap/protocol/tree/dev/audits).
