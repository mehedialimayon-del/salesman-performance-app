# Device approval

The member opens TradeLedger, selects their number and presses Continue. A browser with an existing approved session can reopen the same membership. Lock workspace hides the dashboard on a shared screen. Clearing browser storage or changing browsers requires a new device request.

The project owner reviews pending requests in the dedicated Supabase dashboard, under Table Editor → tradeledger_devices. Confirm the exact phone and its intended member through a trusted owner interaction before approving the specific row. A member number or a matching timestamp alone is insufficient evidence of identity. If the request cannot be reliably attributed, leave it pending. Set only that row’s status to approved within 24 hours. Set the specific row to revoked to withdraw access. Approval is available through project administration, including for the first owner phone. No app user can approve a device.

This flow requires Supabase Anonymous Sign-Ins to be enabled by an authorized project administrator. Keep Auth signup rate limits in place. Use HTTPS and isolated TradeLedger browser storage in production. The client needs the dedicated project's origin and publishable key in deployment.json. Never use a service-role key in the browser.

The financial schema in 002_finance.sql adds order-time selling prices and private sourcing-cost snapshots, multi-line outlet orders, delivery receipts, dues and expenses. Today Sales sums amounts actually collected on the local business date. The catalogue displays selling prices. Previous order and chat history must be reconciled privately before replacing an existing installation.
