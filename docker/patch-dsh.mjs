import { chmod, copyFile, cp, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const moduleRoot = process.argv[2];
if (!moduleRoot) {
  throw new Error("Не указан путь к каталогу модулей");
}

const dshRoot = path.join(moduleRoot, "@deepseek-ai", "dsh");
const dshManifestPath = path.join(dshRoot, "package.json");
const packageRoot = path.join(moduleRoot, "@deepseek-ai");
const frontendDirectory = path.join(packageRoot, "dsh-web-frontend", "dist");
const frontendIndex = path.join(frontendDirectory, "index.html");
const authBootstrapTarget = path.join(frontendDirectory, "auth-bootstrap.js");
const faviconSource = path.join(frontendDirectory, "favicon.svg");
const relayFaviconTarget = "/opt/dsh-container/auth-relay/favicon.svg";
const connectionServer = path.join(packageRoot, "dsh-client-connection", "lib", "index.js");
const webServerPackage = path.join(packageRoot, "dsh-host-webserver", "lib", "index.js");
const settingsModelsClient = path.join(
  packageRoot,
  "dsh-client-ui-settings-models",
  "lib",
  "client.js",
);
const webAppPatch = path.join(packageRoot, "dsh-web-app", "cordis.patch.yml");
const containerPluginSource = "/tmp/dsh-container-plugin";
const containerPluginTarget = path.join(moduleRoot, "dsh-container-plugin");
const containerPluginManifest = path.join(containerPluginTarget, "package.json");

function requireUniqueMatch(source, pattern, message) {
  if ((source.match(pattern)?.length ?? 0) !== 1) {
    throw new Error(message);
  }
}

const dshManifest = JSON.parse(await readFile(dshManifestPath, "utf8"));
if (typeof dshManifest.version !== "string" || dshManifest.version.length === 0) {
  throw new Error("Не удалось прочитать установленную версию DSH");
}
if (
  dshManifest.dependencies === null
  || typeof dshManifest.dependencies !== "object"
  || Array.isArray(dshManifest.dependencies)
) {
  throw new Error("Манифест установки DSH изменил dependencies — проверьте внедрение плагина");
}

// The container plugin's browser half loads through the same module loader and
// settings slot every first-party browser package uses; assert both contracts
// so a DSH refactor fails the build instead of shipping a blank settings page.
// First-party client bundles are minified in some releases, so match the API
// shape rather than one particular formatting of it.
const moduleLoaderPattern = /window\.__ModuleLoader__\.load\(\{\s*id:\s*["'`]@deepseek-ai\/dsh-client-ui-settings-models["'`]\s*,\s*factory:\s*(?:\(\s*require\s*\)|require)\s*=>/gu;
const settingsSectionPattern = /ctx\.slots\.inject\(\s*["'`]settings\.section["'`]\s*,\s*\(\s*\)\s*=>\s*ctx\.slots\.register\(\{\s*name:\s*["'`]settings\.section["'`]\s*,\s*id:\s*["'`]models["'`]/gu;
// Host-половина плагина контейнера владеет одним web-маршрутом и полагается на
// то, что маршрут авторизует сам Host: Connection по-прежнему проверяет каждый
// маршрут через событие `webserver/authorize`, а WebServer по умолчанию требует
// живой Peer. Обе проверки ниже валят сборку при рефакторинге DSH, вместо того
// чтобы выпустить незащищённый маршрут.
const authorizeListenerPattern = /ctx\.on\(\s*["'`]webserver\/authorize["'`]/gu;
const routeAuthPattern = /auth\s*\?\?\s*["'`]required["'`]/gu;
const webRoutePattern = /register\s*\(\s*route\s*\)\s*\{/gu;
const settingsExtensionSource = await readFile(settingsModelsClient, "utf8");
const connectionExtensionSource = await readFile(connectionServer, "utf8");
const webServerSource = await readFile(webServerPackage, "utf8");

requireUniqueMatch(
  settingsExtensionSource,
  moduleLoaderPattern,
  "Изменился загрузчик браузерных модулей DSH — проверьте точку входа плагина контейнера",
);
requireUniqueMatch(
  settingsExtensionSource,
  settingsSectionPattern,
  "Изменилась точка расширения settings.section в DSH — проверьте регистрацию страницы настроек контейнера",
);
requireUniqueMatch(
  connectionExtensionSource,
  authorizeListenerPattern,
  "DSH Connection больше не перехватывает webserver/authorize — проверьте RPC-канал контейнера",
);
requireUniqueMatch(
  webServerSource,
  routeAuthPattern,
  "Изменилось значение auth по умолчанию для маршрутов DSH Web — проверьте RPC-канал контейнера",
);
requireUniqueMatch(
  webServerSource,
  webRoutePattern,
  "Изменился интерфейс регистрации маршрутов DSH Web — проверьте RPC-канал контейнера",
);

await cp(containerPluginSource, containerPluginTarget, {
  recursive: true,
  force: true,
});

const pluginManifest = JSON.parse(await readFile(containerPluginManifest, "utf8"));
pluginManifest.dshContainer = { dshVersion: dshManifest.version };
await writeFile(containerPluginManifest, `${JSON.stringify(pluginManifest, undefined, 2)}\n`);

if (dshManifest.dependencies[pluginManifest.name] !== pluginManifest.version) {
  dshManifest.dependencies[pluginManifest.name] = pluginManifest.version;
  await writeFile(dshManifestPath, `${JSON.stringify(dshManifest, undefined, 2)}\n`);
}

const containerPluginRow = `    - id: dsh-container
      name: 'dsh-container-plugin'`;
const webProfileAnchor = `    - id: ui-plugin-manager
      name: '@deepseek-ai/dsh-client-ui-plugin-manager'`;
let webProfileSource = await readFile(webAppPatch, "utf8");
const containerPluginRowCount = webProfileSource.split(containerPluginRow).length - 1;
if (containerPluginRowCount === 0) {
  if (webProfileSource.split(webProfileAnchor).length !== 2) {
    throw new Error("Изменился список плагинов DSH Web — проверьте внедрение плагина контейнера");
  }
  webProfileSource = webProfileSource.replace(
    webProfileAnchor,
    `${webProfileAnchor}\n\n${containerPluginRow}`,
  );
  await writeFile(webAppPatch, webProfileSource);
} else if (containerPluginRowCount !== 1) {
  throw new Error("Список плагинов DSH Web содержит повторяющуюся запись контейнера — проверьте внедрение плагина");
}

const moduleTag = '    <script type="module"';
const authBootstrapTag = '    <script src="/auth-bootstrap.js"></script>\n';
let html = await readFile(frontendIndex, "utf8");

if (!html.includes(authBootstrapTag)) {
  if (!html.includes(moduleTag)) {
    throw new Error("Не удалось найти точку входа модулей фронтенда DSH");
  }
  html = html.replace(moduleTag, `${authBootstrapTag}${moduleTag}`);
  await writeFile(frontendIndex, html);
}

await copyFile("/tmp/auth-bootstrap.js", authBootstrapTarget);
await copyFile(faviconSource, relayFaviconTarget);
await chmod(authBootstrapTarget, 0o644);
await chmod(relayFaviconTarget, 0o644);
