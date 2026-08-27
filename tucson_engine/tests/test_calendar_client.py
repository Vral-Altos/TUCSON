from tucson_engine.mcp.calendar_client import _calendar_api_url, _events_path


def test_calendar_events_url_encodes_path_and_query_parameters():
    url = _calendar_api_url(
        _events_path("team@example.com"),
        {"timeMin": "2026-08-27T00:00:00+08:00", "singleEvents": True},
    )

    assert url == (
        "https://www.googleapis.com/calendar/v3/calendars/team%40example.com/events?"
        "timeMin=2026-08-27T00%3A00%3A00%2B08%3A00&singleEvents=true"
    )
