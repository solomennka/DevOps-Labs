from app import app


def test_home_page_returns_html():
    client = app.test_client()

    response = client.get("/")

    assert response.status_code == 200
    assert response.mimetype == "text/html"


def test_blank_note_is_rejected():
    client = app.test_client()

    response = client.post("/api/notes", json={"text": "   "})

    assert response.status_code == 400


def test_bad_pipeline_demo_fails_intentionally():
    actual = len("a")
    expected = len("bb")
    assert actual == expected
