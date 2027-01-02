"""Read the signed-in viewer's own lists and stars. No navigation targets come from the client."""
import re
from urllib.parse import parse_qs, urlsplit

from app.douban_browser import (Expired, MOVIE, Unavailable, check_movie, current_stars,
                                logged_in, official, visible)


HOME = "https://movie.douban.com/"
_ACCOUNT = re.compile(r"/people/([A-Za-z0-9_-]{1,80})/?")
_FILM = re.compile(r"https://movie\.douban\.com/subject/([1-9][0-9]{0,15})/(?:[?#].*)?")
_POSTER = re.compile(r"https://[a-z0-9.-]+\.doubanio\.com/view/photo/[\w./-]{1,400}")


def _authenticated(driver):
    page = urlsplit(driver.current_url)
    if page.scheme != "https" or page.netloc != "movie.douban.com" or not logged_in(driver):
        if page.netloc == "accounts.douban.com" or (
            page.netloc == "movie.douban.com" and visible(driver, '#db-global-nav a[href*="login"]')
        ):
            raise Expired("豆瓣登录已失效，请重新连接")
        raise Unavailable("豆瓣暂时无法确认登录状态")


def _account(driver):
    # Only the signed-in user's own menu. Links in movie reviews may lead to other people.
    links = driver.execute_script("""
        return Array.from(document.querySelectorAll(
            '#db-global-nav .nav-user-account a[href], #db-global-nav .user-account a[href]'
        ), a => a.href)
    """)
    found = set()
    for link in links:
        url = urlsplit(link)
        match = _ACCOUNT.fullmatch(url.path)
        if url.scheme == "https" and url.netloc in ("www.douban.com", "movie.douban.com") and match:
            found.add(match[1])
    if len(found) > 1:
        raise Unavailable("无法确认当前豆瓣账号")
    return next(iter(found), "")


def identify(driver, expected):
    _authenticated(driver)
    account = _account(driver)
    if not account:
        driver.get(HOME + "mine/")
        _authenticated(driver)
        match = _ACCOUNT.fullmatch(urlsplit(driver.current_url).path)
        account = match[1] if match else _account(driver)
        if not account and urlsplit(driver.current_url).path.rstrip("/") == "/mine":
            # The personal movie dashboard stays at /mine/. Its profile header
            # identifies the owner even when the global menu has generic links.
            links = driver.execute_script("""
                return Array.from(document.querySelectorAll('#db-usr-profile a[href]'), a => a.href)
            """)
            ids = set()
            for link in links:
                url = urlsplit(link)
                match = re.fullmatch(r"/people/([A-Za-z0-9_-]{1,80})/wish/?", url.path)
                if url.scheme == "https" and url.netloc == "movie.douban.com" and match:
                    ids.add(match[1])
            if len(ids) == 1:
                account = ids.pop()
    if not account:
        raise Unavailable("无法识别豆瓣账号，请在豆瓣检查登录状态")
    if expected and expected != account:
        raise Expired("豆瓣账号已变更，请重新连接")
    return account


def _parse_page(page, account, start):
    items, seen = [], set()
    for entry in page["films"]:
        match = _FILM.fullmatch(entry["href"])
        title = " ".join(entry["title"].split())[:200]
        if not match or not title:
            raise Unavailable("豆瓣想看页面已变化，请稍后重试")
        subject = match[1]
        if subject in seen:
            continue
        seen.add(subject)
        image = entry["poster"].split("?", 1)[0]
        date = entry["date"].strip()
        items.append(dict(id=subject, title=title, image=image if _POSTER.fullmatch(image) else "",
                          date=date if re.fullmatch(r"\d{4}-\d\d-\d\d", date) else ""))
    if not items and (not page["empty"] or start or page["next"]):
        raise Unavailable("未能确认豆瓣想看片单，请稍后重试")
    offset = None
    if page["next"]:
        url = urlsplit(page["next"])
        offset = start + len(page["films"])
        if (url.scheme != "https" or url.netloc != "movie.douban.com"
                or url.path.rstrip("/") != f"/people/{account}/wish"
                or parse_qs(url.query).get("start") != [str(offset)]):
            raise Unavailable("豆瓣想看片单页码已变化，请刷新")
    return dict(state="read", account=account, items=items, next=offset)


def wishes(driver, expected, start):
    driver.get(HOME)
    account = identify(driver, expected)
    url = HOME + f"people/{account}/wish"
    driver.get(url + f"?start={start}&sort=time&rating=all&filter=all&mode=grid")
    _authenticated(driver)
    if not (official(driver, url) or official(driver, url + "/")) or _account(driver) not in ("", account):
        raise Unavailable("豆瓣想看片单与当前账号不符")
    page = driver.execute_script("""
        const root = document.querySelector('#content');
        if (!root) return null;
        const rows = Array.from(root.querySelectorAll('.grid-view .item'));
        return {
            films: rows.map(row => {
                const link = row.querySelector('.info .title a');
                const image = row.querySelector('.pic img');
                return {href: link?.href || '', title: link?.querySelector('em')?.textContent || link?.textContent || '',
                        poster: image?.getAttribute('data-original') || image?.src || '',
                        date: row.querySelector('.date')?.textContent || ''};
            }),
            next: root.querySelector('.paginator .next a')?.href || '',
            empty: /想看.{0,8}[（(]0[)）]|还没.{0,8}想看|没有想看/.test(root.innerText)
        }
    """)
    if not page:
        raise Unavailable("无法读取豆瓣想看片单")
    return _parse_page(page, account, start)


def rating(driver, expected, subject, imdb):
    url = MOVIE + subject + "/"
    driver.get(url)
    _authenticated(driver)
    check_movie(driver, url, imdb)
    stars = current_stars(driver)
    if not stars and not visible(driver, "#interest_sectl, #interest_sect_level"):
        raise Unavailable("暂时无法读取豆瓣个人评分")
    return dict(state="read", account=identify(driver, expected), stars=stars or 0)
