import unittest

from check_app_server import problem

URL = "https://example.test"


class AppServerTest(unittest.TestCase):
    def test_matching_pairs_pass(self):
        self.assertIsNone(problem("dev", URL, {"ok": True, "dev": True}))
        self.assertIsNone(problem("prod", URL, {"ok": True, "dev": False}))
        self.assertIsNone(problem("prod", URL, {"ok": True}))  # dev 칸이 없던 예전 운영 서버

    def test_mismatch_stops_the_build(self):
        self.assertIn("운영 서버", problem("dev", URL, {"ok": True, "dev": False}))
        self.assertIn("운영 서버", problem("dev", URL, {"ok": True}))
        self.assertIn("개발 서버", problem("prod", URL, {"ok": True, "dev": True}))

    def test_bad_values_stop_the_build(self):
        self.assertIsNotNone(problem("", URL, {"ok": True}))
        self.assertIsNotNone(problem("dev", "", {"ok": True, "dev": True}))
        self.assertIsNotNone(problem("dev", URL + "/", {"ok": True, "dev": True}))
        self.assertIsNotNone(problem("prod", URL, {}))


if __name__ == "__main__":
    unittest.main()
