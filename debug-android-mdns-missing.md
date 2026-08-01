# Debug Session: android-mdns-missing
- **Status**: [OPEN]
- **Issue**: L'APK Android démarre, mais ne découvre pas la box mDNS visible depuis Ubuntu et le laptop de test.
- **Debug Server**: http://192.168.1.100:7777/event
- **Log File**: .dbg/trae-debug-log-android-mdns-missing.ndjson

## Reproduction Steps
1. Installer l'APK debug sur le téléphone Android.
2. Connecter le téléphone au même Wi-Fi que la box DVB-NIP et la machine Ubuntu.
3. Ouvrir l'application et lancer un scan.
4. Vérifier si au moins un service `DVB-NIP` ou `SatBridge` apparaît.

## Hypotheses & Verification
| ID | Hypothesis | Likelihood | Effort | Evidence |
|----|------------|------------|--------|----------|
| A | Le téléphone ne reçoit aucun résultat NSD, malgré le scan démarré. | High | Low | Pending |
| B | Le scan démarre, mais la permission ou l'état réseau Android bloque la découverte réelle. | High | Low | Pending |
| C | Des services arrivent, mais ils sont rejetés ou mal classés côté app Flutter. | Medium | Low | Pending |
| D | La box n'est pas visible depuis le téléphone à cause du Wi-Fi ou d'une isolation locale, alors que Ubuntu la voit bien. | Medium | Medium | Pending |

## Log Evidence

- External runtime evidence from `mdns_responder`: requests observed from phone IPs `192.168.1.42` and later `192.168.1.19`, followed by repeated replies on UDP/5353.
- No application debug log file created yet in `.dbg/trae-debug-log-android-mdns-missing.ndjson`.
- `logcat` shows `WifiService: releaseMulticastLock uid=10475 lockTag=nsdMulticastLock`, confirming Android NSD acquired the multicast lock during scan.
- `logcat` shows `Invalid attribute / Key cannot be empty` while listening on `_http._tcp.local`, triggered by a third-party LAN service with malformed TXT attributes.
- `logcat` also shows repeated `Response has no answers`, meaning Android receives at least some malformed or empty mDNS response packets on the LAN.
- Static code inspection of `mDNS_Ubuntu/mdns_responder.c` confirms `build_response()` returned a packet even when `answer_count == 0`, which matches the Android error `Response has no answers`.

## Verification Conclusion

| ID | Hypothesis | Status | Evidence Summary |
|----|------------|--------|------------------|
| A | Le téléphone ne reçoit aucun résultat NSD, malgré le scan démarré. | ⏳ Inconclusive | Le téléphone émet des requêtes mDNS, mais le callback Flutter n'est pas encore observé. |
| B | Le scan démarre, mais la permission ou l'état réseau Android bloque la découverte réelle. | ❌ Rejected | Le log Android confirme l'acquisition du `nsdMulticastLock`; le téléphone émet des requêtes mDNS sur le LAN. |
| C | Des services arrivent, mais ils sont rejetés ou mal classés côté app Flutter. | ✅ Partially confirmed | Android NSD rejette au moins un service `_http._tcp.local` à cause d'un TXT mal formé (`Key cannot be empty`), avant même que l'app Flutter puisse le traiter. |
| D | La box n'est pas visible depuis le téléphone à cause du Wi-Fi ou d'une isolation locale, alors que Ubuntu la voit bien. | ❌ Rejected | Le responder voit les requêtes du téléphone et lui répond sur le même LAN. |

## Minimal Fix Applied

1. Mobile app no longer scans `_http._tcp`, to avoid unrelated malformed LAN services.
2. Test responder `mDNS_Ubuntu/mdns_responder.c` no longer sends responses when `answer_count == 0`.
3. This NSD-based iteration has been superseded by the raw mDNS Android build `v0.2.0+3`.

## Instrumentation Points

- **B** `preparePermissions / ensurePermissions`: état et demande de permission Wi-Fi proche
- **A** `_startScan`: démarrage global du scan et succès/échec `startDiscovery`
- **C** `_onService`: callback service reçu, résolution, puis classification
- **D** `_stopScan`: fin du scan avec nombre d'événements et de services
