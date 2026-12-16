import assert from "node:assert/strict";
import { Buffer } from "node:buffer";
import { test } from "node:test";
import { parseSetCookie } from "cookie";
import {
  LOGIN_PATH,
  LoginLimiter,
  assertTrustedAuthority,
  clearSessionCookieHeader,
  createKeyVerifier,
  isSecureRequest,
  isTopLevelHtmlNavigation,
  isTrustedRequest,
  issueSessionToken,
  parsePort,
  parseTrustedHosts,
  readAuthenticationKey,
  renderLoginPage,
  safeReturnPath,
  sanitizedProxyError,
  sessionCookieHeader,
  sessionFromCookieHeader,
  verifySessionToken,
  withoutSessionCookie,
} from "../lib.mjs";

test("Ключ различает отсутствие значения и отвергает пустые, управляющие и слишком длинные UTF-8 значения", () => {
  assert.deepEqual(readAuthenticationKey({}), { enabled: false });
  assert.deepEqual(readAuthenticationKey({ DSH_CONTAINER_KEY: "configured-key" }), {
    enabled: true,
    key: "configured-key",
  });
  for (const key of [" \t ", "line\nfeed"]) {
    assert.throws(() => readAuthenticationKey({ DSH_CONTAINER_KEY: key }), /DSH_CONTAINER_KEY/u);
  }
  assert.throws(() => readAuthenticationKey({ DSH_CONTAINER_KEY: "界".repeat(1366) }), /DSH_CONTAINER_KEY/u);
});

test("Порт и trusted-host нормализуются по тем же правилам, что и в DSH", () => {
  assert.equal(parsePort("3080", "PORT"), 3080);
  assert.throws(() => parsePort("not-a-port", "PORT"), /PORT/u);
  assert.deepEqual(parseTrustedHosts(" localhost, 192.168.1.10,dsh.example:8443 "), [
    "localhost",
    "192.168.1.10",
    "dsh.example:8443",
  ]);
  assert.throws(() => parseTrustedHosts(""), /must not be empty/u);
  assert.throws(() => assertTrustedAuthority("dsh.example/route"), /invalid trusted host/u);
});

test("Сравнение ключей сохраняет семантику исходных строк", () => {
  const verifier = createKeyVerifier(" secret ", Buffer.alloc(32, 7));
  assert.equal(verifier(" secret "), true);
  assert.equal(verifier("secret"), false);
});

test("Токен сессии принимает верное значение и отвергает ротацию ключа, подделку и неверный формат", () => {
  const token = issueSessionToken("alpha", Buffer.alloc(32, 1));
  assert.equal(verifySessionToken("alpha", token), true);
  assert.equal(verifySessionToken("beta", token), false);
  const tampered = `${token[0] === "A" ? "B" : "A"}${token.slice(1)}`;
  assert.equal(verifySessionToken("alpha", tampered), false);
  assert.equal(verifySessionToken("alpha", "not-a-token"), false);
});

test("Cookie сессии долговечен, имеет защитные атрибуты и Secure по протоколу прокси", () => {
  const plain = parseSetCookie(sessionCookieHeader("token", false));
  assert.equal(plain.name, "dsh_container_session");
  assert.equal(plain.value, "token");
  assert.equal(plain.httpOnly, true);
  assert.equal(plain.path, "/");
  assert.equal(plain.sameSite, "lax");
  assert.equal(plain.secure, undefined);
  assert.equal(plain.maxAge, 315360000);

  const secure = parseSetCookie(sessionCookieHeader("token", true));
  assert.equal(secure.secure, true);

  const cleared = parseSetCookie(clearSessionCookieHeader(true));
  assert.equal(cleared.name, "dsh_container_session");
  assert.equal(cleared.value, "");
  assert.equal(cleared.maxAge, 0);
});

test("Cookie аутентификации читается и точно удаляется перед пересылкой", () => {
  const header = "theme=dark; dsh_container_session=secret-token; other=value";
  assert.equal(sessionFromCookieHeader(header), "secret-token");
  assert.equal(withoutSessionCookie(header), "theme=dark; other=value");
  assert.equal(withoutSessionCookie("dsh_container_session=x"), undefined);
  assert.equal(withoutSessionCookie(undefined), undefined);
});

test("Проверка Host, Origin и Fetch Metadata выполняется до аутентификации", () => {
  const trusted = ["dsh.example", "192.168.1.3:3080"];
  assert.equal(isTrustedRequest({ host: "localhost:3080" }, trusted), true);
  assert.equal(isTrustedRequest({ host: "127.99.1.2:3080" }, trusted), true);
  assert.equal(isTrustedRequest({ host: "dsh.example:443" }, trusted), true);
  assert.equal(isTrustedRequest({ host: "192.168.1.3:3080" }, trusted), true);
  assert.equal(isTrustedRequest({ host: "192.168.1.3:80" }, trusted), false);
  assert.equal(isTrustedRequest({ host: "untrusted.example" }, trusted), false);
  assert.equal(isTrustedRequest({ host: "dsh.example", "sec-fetch-site": "cross-site" }, trusted), false);
  assert.equal(isTrustedRequest({ host: "dsh.example", origin: "https://evil.example" }, trusted), false);
  assert.equal(isTrustedRequest({ host: "dsh.example", origin: "https://dsh.example" }, trusted), true);
  assert.equal(isTrustedRequest({}, trusted), false);
});

test("Определение Secure читает первое значение Forwarded или X-Forwarded-Proto", () => {
  assert.equal(isSecureRequest({ forwarded: "for=192.0.2.1; proto=https; host=dsh.example" }), true);
  assert.equal(isSecureRequest({ forwarded: "proto=http", "x-forwarded-proto": "https" }), false);
  assert.equal(isSecureRequest({ "x-forwarded-proto": "https, http" }), true);
  assert.equal(isSecureRequest({ "x-forwarded-proto": "http" }), false);
  assert.equal(isSecureRequest({}), false);
});

test("Возврат принимает только относительные пути того же сайта и не зацикливает страницу входа", () => {
  assert.equal(safeReturnPath("/settings?tab=container#security"), "/settings?tab=container#security");
  for (const value of [undefined, "", "https://evil.example/", "//evil.example/", "/\\evil", LOGIN_PATH, `${LOGIN_PATH}?x=1`, "/bad\npath"]) {
    assert.equal(safeReturnPath(value), "/");
  }
});

test("Перенаправляется только навигация верхнего уровня; API, ресурсы и не-GET запросы остаются 401", () => {
  assert.equal(isTopLevelHtmlNavigation({ method: "GET", headers: { accept: "text/html" } }, "/settings"), true);
  assert.equal(isTopLevelHtmlNavigation({ method: "GET", headers: { "sec-fetch-mode": "navigate" } }, "/"), true);
  assert.equal(isTopLevelHtmlNavigation({ method: "GET", headers: { accept: "text/html" } }, "/api/export"), false);
  assert.equal(isTopLevelHtmlNavigation({ method: "GET", headers: { accept: "text/css" } }, "/app.css"), false);
  assert.equal(isTopLevelHtmlNavigation({ method: "POST", headers: { accept: "text/html" } }, "/"), false);
});

test("Ограничитель входа допускает пять неудач подряд, восстанавливает одну в минуту, сбрасывается при успехе и хранит не больше лимита записей", () => {
  const limiter = new LoginLimiter({
    refillMilliseconds: 60_000,
    idleMilliseconds: 120_000,
    maxEntries: 2,
  });
  for (let index = 0; index < 5; index += 1) {
    assert.equal(limiter.recordFailure("peer-a", 0).allowed, true);
  }
  assert.deepEqual(limiter.recordFailure("peer-a", 1), { allowed: false, retryAfterSeconds: 60 });
  assert.equal(limiter.recordFailure("peer-a", 60_000).allowed, true);
  assert.equal(limiter.recordFailure("peer-a", 60_001).allowed, false);
  limiter.reset("peer-a");
  assert.equal(limiter.recordFailure("peer-a", 60_002).allowed, true);
  limiter.recordFailure("peer-b", 60_002);
  limiter.recordFailure("peer-c", 60_002);
  assert.equal(limiter.size, 2);
  limiter.recordFailure("peer-d", 200_003);
  assert.equal(limiter.size, 1);
});

test("Страница входа не вставляет внешние next и favicon без экранирования", () => {
  const page = renderLoginPage({
    headers: {},
    next: '/settings?value="><script id="next-probe"></script>',
    faviconDataUrl: 'data:image/svg+xml,"><script id="favicon-probe"></script>',
  });
  assert.doesNotMatch(page, /<script id="next-probe">/u);
  assert.doesNotMatch(page, /<script id="favicon-probe">/u);
});

test("Лог ошибок прокси содержит только допустимые коды и не раскрывает детали исключения", () => {
  const error = Object.assign(new Error("secret-key Cookie: dsh_container_session=token"), { code: "ECONNREFUSED" });
  const recognized = sanitizedProxyError(error);
  assert.match(recognized, /ECONNREFUSED/u);
  assert.doesNotMatch(recognized, /secret-key|Cookie|dsh_container_session|token/u);

  const malicious = sanitizedProxyError({ code: "bad value: secret", message: "private detail" });
  assert.doesNotMatch(malicious, /bad value|secret|private detail/u);
});
