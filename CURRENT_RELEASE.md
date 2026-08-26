# CURRENT RELEASE — TUCSON

Updated: 26/08/26 17:22

Next task:
1. Store the fresh Notion `refresh_token` from the successful 26/08/26 consent run in `tucson-notion-mcp-refresh-token`.
2. Re-run `python3 scripts/oauth_setup_calendar.py` with the broadened scope set and write the refreshed token back into `gcp_refresh_token_1`.
3. Verify the hosted Notion and Calendar clients through committed code only, then finish wiring `status_query` end-to-end.
