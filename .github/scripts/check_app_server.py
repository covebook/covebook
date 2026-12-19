"""앱이 볼 서버가 맞는지 빌드 전에 확인한다: 개발용 앱은 개발 서버, 스토어 앱은 운영 서버(/healthz의 dev).

값은 환경 변수 APP_ENV(dev | prod)와 SERVER_URL. 서버가 꺼져 있거나 짝이 다르면 빌드를 멈춘다.
"""
import json
import os
import sys
import time
import urllib.request


def problem(app_env, url, health):
    """짝이 맞으면 None, 아니면 이유"""
    if app_env not in ("dev", "prod"):
        return f"APP_ENV는 dev 또는 prod여야 한다: {app_env!r}"
    if not url.startswith("https://") or url.endswith("/"):
        return f"SERVER_URL은 https://로 시작하고 /로 끝나지 않아야 한다: {url!r}"
    if health.get("ok") is not True:
        return "서버가 정상이 아니다"
    if (health.get("dev") is True) != (app_env == "dev"):
        return f"{app_env} 앱인데 {'개발' if health.get('dev') else '운영'} 서버다"
    return None


def main():
    app_env, url = os.environ.get("APP_ENV", ""), os.environ.get("SERVER_URL", "")
    health = {}
    for wait in (0, 20, 40, 60):  # 서버가 막 다시 뜨는 중일 수 있다
        time.sleep(wait)
        try:
            # 서버 앞의 Cloudflare가 urllib 기본 User-Agent를 403으로 막는다
            request = urllib.request.Request(url + "/healthz", headers={"User-Agent": "covebook-ci"})
            with urllib.request.urlopen(request, timeout=15) as r:
                health = json.load(r)
            break
        except (OSError, ValueError) as e:
            print(f"healthz: {type(e).__name__}", file=sys.stderr)
    reason = problem(app_env, url, health)
    if reason:
        sys.exit(f"::error::{reason} ({url})")
    print(f"{app_env} 앱 → {url} 확인")


if __name__ == "__main__":
    main()
