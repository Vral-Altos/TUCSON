# CURRENT RELEASE — TUCSON

Updated: 26/08/26 19:07

Next task:
1. Run `python3 scripts/oauth_setup_notion.py`; it now persists the fresh Notion `client_id` and `refresh_token` directly to Secret Manager without printing token material.
2. Re-run `python3 scripts/oauth_setup_calendar.py` with the broadened scope set and write the refreshed token back into `gcp_refresh_token_1`.
3. Verify the hosted Notion and Calendar clients through committed code only, then finish wiring `status_query` end-to-end.
