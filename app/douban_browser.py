"""Isolated Douban UI. Only a confirmed, account-scoped 'rate' operation can edit a film.

Chromium runs only during an explicit login or sync operation. Never pass
session cookies to the web UI or share the browser with the site indexers.
"""
import base64
import os
import re
import secrets
import shutil
import stat
import sys
import tempfile
import threading
import time
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlsplit

from selenium import webdriver
from selenium.common.exceptions import StaleElementReferenceException, TimeoutException
from selenium.webdriver.chrome.service import Service
from selenium.webdriver.common.by import By
from selenium.webdriver.support.ui import WebDriverWait

from app import douban_sandbox as sandbox

LOGIN = "https://accounts.douban.com/passport/login"
MOVIE = "https://movie.douban.com/subject/"
LABELS = ("很差", "较差", "还行", "推荐", "力荐")
UNKNOWN = "未确认同步结果，请在豆瓣核对后再决定是否重试"


class Unavailable(Exception):
    pass


class Expired(Unavailable):
    pass


def visible(driver, selector):
    return [el for el in driver.find_elements(By.CSS_SELECTOR, selector) if el.is_displayed()]


def official(driver, url):
    current = urlsplit(driver.current_url)
    expected = urlsplit(url)
    return (current.scheme, current.netloc, current.path) == (expected.scheme, expected.netloc, expected.path)


def logged_in(driver):
    return bool(visible(driver, "#db-global-nav .nav-user-account, #db-global-nav .user-account"))


class RestrictedDriver(Service):
    """Use the pinned Selenium service lifecycle with a fail-closed child launcher."""

    def __init__(self, owner, home):
        self.owner = owner
        # Never inherit the main application's environment, proxy or display.
        super().__init__(sys.executable, env={
            "PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "HOME": home,
            "TMPDIR": home, "XDG_RUNTIME_DIR": home, "XDG_CACHE_HOME": home,
        })

    def command_line_args(self):
        return ["-ISB", sandbox.__file__, self.owner, str(self.port)]


def _check_directory(directory, uid, private=False):
    info = directory.lstat()
    if not stat.S_ISDIR(info.st_mode) or directory.resolve(strict=True) != directory or info.st_uid != uid:
        raise Unavailable("豆瓣登录目录权限异常")
    if info.st_mode & (0o077 if private else 0o066):
        raise Unavailable("豆瓣登录目录需要限制为仅属主可读写")


def _make_directory(path):
    # Only the browser's 0700 subtree needs to be accessible after dropping UID.
    path.mkdir(mode=0o700)
    if os.geteuid() == 0:
        path.chmod(0o711)


@contextmanager
def chromium(directory):
    profile = directory / "profile"
    uid = os.geteuid() or sandbox.BROWSER_UID
    if not profile.exists():
        profile.mkdir(mode=0o700)
        if not os.geteuid():
            os.chown(profile, uid, uid, follow_symlinks=False)
    _check_directory(profile, uid, private=True)
    with tempfile.TemporaryDirectory(prefix="row9-douban-", dir="/tmp") as home:
        if not os.geteuid():
            os.chown(home, uid, uid, follow_symlinks=False)
        options = webdriver.ChromeOptions()
        options.ignore_local_proxy_environment_variables()
        options.binary_location = sandbox.CHROME
        options.accept_insecure_certs = False
        # Docker blocks unprivileged namespaces here. Only RestrictedDriver
        # can launch this browser. Its kernel policy is installed before exec.
        # Render the regular login panel off-screen without sharing the app's X display.
        for arg in ("--ozone-platform=headless", "--no-sandbox", "--no-zygote", "--disable-breakpad",
                    "--no-first-run", "--no-default-browser-check",
                    "--disable-background-networking", "--disable-sync", "--disable-extensions",
                    "--disable-dev-shm-usage", "--remote-debugging-pipe", "--disable-gpu", "--in-process-gpu",
                    "--disable-quic", "--no-proxy-server", "--window-size=1120,800",
                    "--disk-cache-dir=" + home + "/cache", "--user-data-dir=" + str(profile)):
            options.add_argument(arg)
        options.add_experimental_option("prefs", {
            "credentials_enable_service": False, "profile.password_manager_enabled": False,
            "profile.default_content_setting_values.notifications": 2, "download_restrictions": 3,
        })
        service = RestrictedDriver(directory.name, home)
        try:
            driver = webdriver.Chrome(service=service, options=options)
        except Exception:
            service.stop()
            raise Unavailable("无法启动隔离的豆瓣浏览器，请检查系统支持和目录权限") from None
        try:
            driver.set_page_load_timeout(10)
            yield driver
        finally:
            driver.quit()


def login(driver, publish, canceled, deadline):
    driver.get(LOGIN)
    wait = WebDriverWait(driver, 8)
    switch = wait.until(lambda d: visible(d, "a.quick.icon-switch"))
    if not official(driver, LOGIN) or canceled.is_set():
        raise Unavailable("豆瓣登录页暂不可用")
    switch[0].click()

    def panel(d):
        if not official(d, LOGIN):
            return None
        return d.execute_script("""
            // Render the complete provider panel, including its heading and
            // instructions, at a readable size even on compact screens.
            for (const el of document.querySelectorAll("canvas,img")) {
                const r = el.getBoundingClientRect();
                if (r.width < 100 || r.width > 380 || Math.abs(r.width-r.height) > 10 ||
                    ("complete" in el && (!el.complete || el.naturalWidth < 80))) continue;
                for (let node=el.parentElement; node && node !== document.body; node=node.parentElement) {
                    if (node.offsetWidth > 560) break;
                    if (node.innerText.includes("二维码登录") && node.innerText.includes("扫一扫")) return node;
                }
            }
            return null;
        """)

    box = wait.until(panel)
    screen = box.screenshot_as_png
    if panel(driver) != box or len(screen) > 950_000:
        raise Unavailable("请重新获取豆瓣二维码")
    publish("scan", base64.b64encode(screen).decode("ascii"))
    while time.monotonic() < deadline and not canceled.wait(1):
        if not official(driver, LOGIN):
            break
        try:
            text = driver.find_element(By.TAG_NAME, "body").text
        except StaleElementReferenceException:
            continue
        if re.search("刷新二维码|已过期|已失效|点击刷新|重新获取", text):
            raise Unavailable("二维码已过期，请重新获取")
        if re.search("已扫描|扫码成功|确认登录|已扫码", text):
            publish("confirm", None)
        if "登录成功" in text:
            break
    else:
        raise Unavailable("二维码已过期，请重新获取")
    publish("checking", None)
    if canceled.is_set():
        return
    driver.get("https://movie.douban.com/")
    if not official(driver, "https://movie.douban.com/") or not logged_in(driver):
        raise Unavailable("未确认豆瓣登录，请在豆瓣 App 检查登录状态")


def check_movie(driver, url, imdb):
    if not official(driver, url):
        raise Unavailable("豆瓣页面发生跳转，已停止同步")
    if not logged_in(driver):
        if visible(driver, '#db-global-nav a[href*="login"]'):
            raise Expired("豆瓣登录已失效，请重新连接")
        raise Unavailable("豆瓣暂时无法确认登录状态")
    info = visible(driver, "#info")
    if len(info) != 1 or re.findall(r"\btt[0-9]{7,12}\b", info[0].text) != [imdb]:
        raise Unavailable("豆瓣影片编号不匹配，已停止同步")


def current_stars(driver):
    for field in driver.find_elements(By.CSS_SELECTOR, "#interest_sectl #n_rating, #interest_sect_level #n_rating"):
        value = field.get_attribute("value")
        if value in ("1", "2", "3", "4", "5"):
            return int(value)
    for n in range(1, 6):
        if visible(driver, f"#interest_sectl .rating{n}-t"):
            return n
    return None


def rate(driver, subject, imdb, stars):
    """Use the film's own five-star control. Never send a review or change its visibility."""
    url = MOVIE + subject + "/"
    driver.get(url)
    check_movie(driver, url, imdb)
    if current_stars(driver) == stars:
        return
    choices = visible(driver, "#interest_sectl [title], #interest_sect_level [title]")
    buttons = [el for el in choices if el.get_attribute("title") in LABELS and el.is_enabled()]
    if tuple(el.get_attribute("title") for el in buttons) != LABELS:
        raise Unavailable("豆瓣评分控件不可用，请手动评分")
    if not official(driver, url):
        raise Unavailable("豆瓣页面已切换")
    buttons[stars - 1].click()
    # Some versions update an existing rating inline. Others show the normal
    # watched dialog. Never guess a submit button or make a second submission.
    try:
        forms = WebDriverWait(driver, 3).until(lambda d: visible(d, "form#interest_form, form[name=interest_form]"))
    except TimeoutException:
        forms = []
    if forms:
        if len(forms) != 1 or not official(driver, url):
            raise Unavailable(UNKNOWN)
        form = forms[0]
        action = urlsplit(form.get_attribute("action") or "")
        if (action.scheme != "https" or action.netloc != "movie.douban.com"
                or not re.fullmatch(r"/(?:j/)?subject/" + subject + r"/interest/?", action.path)):
            raise Unavailable("豆瓣确认页已变化，请手动评分")
        values = form.find_elements(By.CSS_SELECTOR, 'input[name="rating"]')
        if not any(el.get_attribute("value") == str(stars) and
                   (el.get_attribute("type") == "hidden" or el.is_selected()) for el in values):
            raise Unavailable("豆瓣星级未确认，请手动评分")
        if not form.find_elements(By.CSS_SELECTOR, 'input[name="interest"][value="collect"]:checked, input[type="hidden"][name="interest"][value="collect"]'):
            raise Unavailable("豆瓣未确认「看过」状态")
        for field in form.find_elements(By.CSS_SELECTOR, 'input[type="checkbox"]:checked'):
            if field.get_attribute("name") in ("share-shuo", "share", "share_weibo"):
                if not field.is_displayed():
                    raise Unavailable("请在豆瓣确认分享设置")
                field.click()
                if field.is_selected():
                    raise Unavailable("请在豆瓣确认分享设置")
        submit = visible(form, 'input[type="submit"],button[type="submit"]')
        if len(submit) != 1 or not official(driver, url):
            raise Unavailable("未找到豆瓣保存按钮")
        submit[0].click()
        WebDriverWait(driver, 4).until(lambda d: not visible(d, "form#interest_form,form[name=interest_form]"))
    driver.get(url)
    check_movie(driver, url, imdb)
    if current_stars(driver) != stars:
        raise Unavailable(UNKNOWN)


def token():
    return secrets.token_hex(16)


def failure(message):
    return {"state": "error", "message": message}


class Browser:
    """One browser at a time. Only the initiating account and attempt can poll the login."""

    def __init__(self, profiles):
        self.profiles = Path(profiles).resolve(strict=True)
        self.lock = threading.Lock()
        self.busy = False
        self.active_owner = None
        self.pending = None
        self.last = {}

    @classmethod
    def local(cls):
        if sandbox.abi() < 4:
            raise Unavailable("当前系统不支持豆瓣浏览器所需的 Landlock 隔离")
        root = sandbox.PROFILES
        if not root.exists():
            _make_directory(root)
        _check_directory(root, os.geteuid())
        worker = cls(root)
        # A stopped container may have left a half-completed login.
        for path in root.iterdir():
            if re.fullmatch("[0-9a-f]{64}", path.name) and not path.is_symlink() and path.is_dir():
                if not (path / ".connected").exists():
                    shutil.rmtree(path)
        return worker

    def _connection(self, owner):
        directory = self.profiles / owner
        if not directory.exists():
            return None
        _check_directory(directory, os.geteuid())
        path = directory / ".connected"
        if not path.exists():
            return None
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise Unavailable("豆瓣连接标记权限异常")
        value = path.read_text()
        if not re.fullmatch("[0-9a-f]{32}", value):
            raise Unavailable("豆瓣连接标记无效")
        return value

    def handle(self, packet):
        owner = packet.get("owner")
        if not isinstance(owner, str) or not re.fullmatch("[0-9a-f]{64}", owner):
            return failure("无效的账号")
        action = packet.get("action")
        profile = self.profiles / owner
        with self.lock:
            connection = self._connection(owner)
            if action == "status":
                return ({"state": "connected", "connection": connection} if connection
                        else {"state": "disconnected"})
            if action == "retire":
                # Internal only. A retired viewing revision must never finish a
                # pending QR login or leave a usable browser profile behind.
                self.last.pop(owner, None)
                if self.pending and self.pending["owner"] == owner:
                    self.pending["stop"].set()
                    self.pending["status"] = {"state": "disconnected"}
                elif self.active_owner == owner:
                    (profile / ".connected").unlink(missing_ok=True)
                elif profile.exists():
                    shutil.rmtree(profile)
                return {"state": "disconnected"}
            if action in ("poll", "cancel"):
                item = self.pending
                if not item or item["owner"] != owner or packet.get("attempt") != item["id"]:
                    prev = self.last.get(owner)
                    if prev and prev[0] == packet.get("attempt"):
                        return prev[1]
                    return failure("扫码已结束，请重新连接")
                if action == "cancel":
                    item["stop"].set()
                    item["status"] = {"state": "disconnected"}
                return item["status"]
            if self.busy:
                return failure("豆瓣浏览器正在使用，请稍后重试")
            if action == "start":
                if connection:
                    return {"state": "connected", "connection": connection}
                item = dict(owner=owner, id=token(), stop=threading.Event(), status={"state": "starting"})
                self.pending = item
                self.busy = True
                self.last.pop(owner, None)
                threading.Thread(target=self._connect, args=(profile, item), daemon=True).start()
                return {"state": "starting", "attempt": item["id"]}
            if not connection or packet.get("connection") != connection:
                return failure("豆瓣连接已变更，请重新确认")
            if action == "disconnect":
                shutil.rmtree(profile)
                self.last.pop(owner, None)
                return {"state": "disconnected"}
            if action == "wishes":
                if type(packet.get("start")) is not int or not 0 <= packet["start"] <= 100000:
                    return failure("无效的想看片单页码")
            elif action in ("rate", "rating"):
                if (not re.fullmatch("[1-9][0-9]{0,15}", packet.get("subject", ""))
                        or not re.fullmatch("tt[0-9]{7,12}", packet.get("imdb", ""))):
                    return failure("无效的影片")
                if action == "rate" and (type(packet.get("stars")) is not int or not 1 <= packet["stars"] <= 5):
                    return failure("无效的评分")
            else:
                return failure("无效的豆瓣操作")
            self.busy = True
            self.active_owner = owner
        try:
            with chromium(profile) as driver:
                if action in ("wishes", "rating"):
                    from app import douban_reader
                    if action == "wishes":
                        return douban_reader.wishes(driver, packet.get("account"), packet["start"])
                    return douban_reader.rating(driver, packet.get("account"), packet["subject"], packet["imdb"])
                rate(driver, packet["subject"], packet["imdb"], packet["stars"])
            return {"state": "synced"}
        except Expired as error:
            with self.lock:
                (profile / ".connected").unlink(missing_ok=True)
                self.last.pop(owner, None)
                shutil.rmtree(profile, ignore_errors=True)
            return failure(str(error))
        except Unavailable as error:
            return failure(str(error))
        except Exception:
            return failure(UNKNOWN if action == "rate" else "读取豆瓣失败，请稍后重试")
        finally:
            with self.lock:
                if not (profile / ".connected").exists():
                    shutil.rmtree(profile, ignore_errors=True)
                self.active_owner = None
                self.busy = False

    def _connect(self, profile, item):
        def publish(state, image):
            with self.lock:
                if not item["stop"].is_set():
                    item["status"] = {"state": state}
                    if image:
                        item["status"]["screen"] = image

        result = failure("无法启动豆瓣登录，请重试")
        try:
            if profile.exists():
                shutil.rmtree(profile)
            _make_directory(profile)
            with chromium(profile) as driver:
                login(driver, publish, item["stop"], time.monotonic() + 150)
            result = {"state": "connected", "connection": token()}
        except Unavailable as error:
            result = failure(str(error))
        except Exception:
            result = failure("无法完成豆瓣登录，请重新连接")
        finally:
            with self.lock:
                try:
                    if item["stop"].is_set():
                        result = {"state": "disconnected"}
                    if result["state"] == "connected":
                        with os.fdopen(os.open(profile / ".connected",
                                               os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as marker:
                            marker.write(result["connection"])
                    elif profile.exists():
                        shutil.rmtree(profile)
                except OSError:
                    result = failure("无法保存豆瓣登录状态")
                self.last[item["owner"]] = item["id"], result
                self.pending = None
                self.busy = False
