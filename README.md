# SatBridge Discovery

Projet Flutter Android prêt à ouvrir dans Android Studio pour fabriquer une APK
de découverte mDNS sur smartphone et tablette.

## Cible fonctionnelle

L’application découvre sur le LAN :

- `SatBridge` via `_satbridge._tcp`
- les passerelles `DVB-NIP` via `_dvbservdsc._tcp`
- les services `_http._tcp` comme contexte réseau complémentaire

## Point Android important

Le projet utilise :

- `nsd: 3.0.0`
- avec `nsd_android: 2.2.0` dans `pubspec.lock`

Le sous-module Android du plugin indique explicitement avoir ajouté le
`WifiManager.MulticastLock` dans son historique. Le manifeste du projet garde
donc bien `CHANGE_WIFI_MULTICAST_STATE`, conformément au besoin Android mDNS.

## Dossier à ouvrir

Ouvrir directement :

```text
/home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter
```

dans Android Studio, ou en ligne de commande avec Flutter.

## Build rapide

```bash
cd /home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter
flutter pub get
flutter build apk --debug
flutter build apk --release
```

## Fichier guide

Le détail d’installation Android/Flutter et les étapes Android Studio sont dans
[README_ANDROID.md](file:///home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter/README_ANDROID.md).
