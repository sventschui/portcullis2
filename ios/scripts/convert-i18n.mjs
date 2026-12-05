#!/usr/bin/env node
// Converts the Expo app's i18next resources (app/src/i18n/resources/{en,de}.ts) and push alert
// texts (app/plugins/push-strings.js) into the native
// String Catalog (ios/Portcullis/Resources/Localizable.xcstrings). Migration aid while both apps
// exist: re-run after a string changes in the Expo app. Once the Expo app is gone, edit the
// catalog in Xcode instead and delete this script.
//
// Keys keep their dotted i18next paths ("setup.wifi.title"). Named placeholders stay `{{name}}`
// and are filled by `L10n` at runtime, so translators can reorder them freely. i18next plural
// pairs (`key_one` / `key_other`) become one key with native plural variations; there `{{count}}`
// becomes `%lld`, the argument iOS selects the plural form with.
//
// Usage: node ios/scripts/convert-i18n.mjs   (Node 23+, which strips TypeScript types natively)
import { writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const resources = join(here, "../../app/src/i18n/resources");
const output = join(here, "../Portcullis/Resources/Localizable.xcstrings");
const languages = ["en", "de"];

async function load(language) {
    // Node strips the TypeScript types; the type-only import in de.ts disappears with them.
    return (await import(pathToFileURL(join(resources, `${language}.ts`)).href))[language];
}

function flatten(object, prefix = "", into = {}) {
    for (const [key, value] of Object.entries(object)) {
        const path = prefix ? `${prefix}.${key}` : key;
        if (typeof value === "string") {
            into[path] = value;
        } else {
            flatten(value, path, into);
        }
    }
    return into;
}

// The APNs alert texts (`loc-key`s the server sends) live next to the app strings; iOS resolves
// them from the same compiled Localizable.strings.
const { pushStrings } = createRequire(import.meta.url)(join(here, "../../app/plugins/push-strings.js"));
// Texts only the native app shows.
const nativeStrings = {
    en: {
        // A visit row titled "Prey detected" adds only the confidence.
        "events.prey.confidenceOnly": "{{confidence}} confidence",
        // How adding an account can end without a password.
        "users.notAddedTitle": "{{username}} wasn’t added",
        "users.notAddedBody":
            "The connection dropped, and there is no account with this name. You can add it again.",
        "users.unknownTitle": "Couldn’t confirm whether {{username}} was added",
        "users.unknownBody":
            "The connection dropped and the account list couldn’t be loaded, so the account may already exist. Reconnect to your Portcullis, then check again.",
    },
    de: {
        "events.prey.confidenceOnly": "{{confidence}} Sicherheit",
        "users.notAddedTitle": "{{username}} wurde nicht angelegt",
        "users.notAddedBody":
            "Die Verbindung brach ab und es gibt kein Konto mit diesem Namen. Du kannst es erneut anlegen.",
        "users.unknownTitle": "Unklar, ob {{username}} angelegt wurde",
        "users.unknownBody":
            "Die Verbindung brach ab und die Kontoliste konnte nicht geladen werden. Das Konto existiert möglicherweise bereits. Verbinde dich wieder mit deinem Portcullis und prüfe dann erneut.",
    },
};
const tables = Object.fromEntries(
    await Promise.all(
        languages.map(async (language) => [
            language,
            { ...flatten(await load(language)), ...pushStrings[language], ...nativeStrings[language] },
        ]),
    ),
);
const strings = {};
const unit = (value) => ({ stringUnit: { state: "translated", value } });
for (const key of Object.keys(tables.en).sort()) {
    const plural = /^(.*)_(zero|one|two|few|many|other)$/.exec(key);
    if (plural) {
        const [, base, category] = plural;
        strings[base] ??= { extractionState: "manual", localizations: {} };
        for (const language of languages) {
            const value = tables[language][key];
            if (value === undefined) {
                throw new Error(`${language} is missing ${key}`);
            }
            const localization = (strings[base].localizations[language] ??= {
                variations: { plural: {} },
            });
            // `{{display}}` was the formatted count plus "+" when more may exist; iOS needs the
            // number itself in a plural variation, so it becomes `%lld{{more}}`.
            localization.variations.plural[category] = unit(
                value.replaceAll("{{count}}", "%lld").replaceAll("{{display}}", "%lld{{more}}"),
            );
        }
        continue;
    }
    strings[key] = {
        extractionState: "manual",
        localizations: Object.fromEntries(
            languages.map((language) => {
                const value = tables[language][key];
                if (value === undefined) {
                    throw new Error(`${language} is missing ${key}`);
                }
                return [language, unit(value)];
            }),
        ),
    };
}
writeFileSync(
    output,
    `${JSON.stringify({ sourceLanguage: "en", strings, version: "1.0" }, null, 2)}\n`,
);
console.log(`${Object.keys(strings).length} keys → ${output}`);
