# Android Studio / APK

## Ce que contient ce dossier

`mobile_flutter/` est un projet Flutter Android prêt pour :

- import dans Android Studio
- `flutter pub get`
- génération d’APK debug et release

Il vise les deux profils mDNS validés sur votre LAN :

- `SatBridge` via `_satbridge._tcp`
- `DVB-NIP` via `_dvbservdsc._tcp`

## Moteur mDNS V2

Cette V2 n'utilise plus le plugin Flutter `nsd` comme moteur principal.
La découverte passe désormais par un bridge Android natif :

- `MethodChannel` pour démarrer / arrêter un scan
- `EventChannel` pour remonter les snapshots de services
- socket UDP multicast sur `224.0.0.251:5353`
- parsing manuel des enregistrements `PTR`, `SRV`, `TXT`, `A` et `AAAA`

Objectif : se rapprocher du comportement du script de référence
`DiscoveryAPP/discover_app.py` et éviter les limitations de `NsdManager`
observées sur le réseau de test.

## Vérification du point multicast Android

Exigence projet : Android doit acquérir un `WifiManager.MulticastLock` avant une
écoute mDNS fiable.

Dans cette V2 :

- le code Kotlin ouvre directement le socket multicast
- le `MulticastLock` est acquis à l'ouverture du scan puis relâché à la fin
- le manifeste garde aussi `android.permission.CHANGE_WIFI_MULTICAST_STATE`

Donc, pour cette base APK, **le point bloquant MulticastLock reste bien couvert**.

## Ouvrir dans Android Studio

1. Ouvrir Android Studio
2. `Open`
3. sélectionner :

```text
/home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter
```

4. laisser Android Studio indexer le projet
5. si `local.properties` manque, laisser Flutter/Android Studio le régénérer

## Pré-requis

- Flutter SDK installé
- Android SDK installé
- Java 17 recommandé
- un téléphone Android ou un émulateur avec Wi-Fi utilisable

Version visible dans l'application : `v0.2.0+3`

## Correction si Gradle échoue avec `Unsupported class file major version 69`

Cette erreur indique en pratique que Flutter/Gradle tourne avec un **JDK trop récent**
(souvent Java 25 sur Ubuntu récent) alors que la chaîne Android du projet attend
un JDK supporté, typiquement **Java 17**.

Sur Ubuntu, vérifier d’abord :

```bash
java -version
flutter doctor -v
```

Puis forcer Java 17 pour la session :

```bash
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export PATH="$JAVA_HOME/bin:$PATH"
java -version
flutter doctor -v
```

Ensuite relancer :

```bash
cd /home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter
flutter clean
flutter pub get
flutter analyze
flutter build apk --debug
```

Le projet a aussi été ajusté vers :

- Android Gradle Plugin `8.13.2`
- Kotlin `2.1.0`
- Gradle wrapper `8.14`

mais **même avec ça**, il vaut mieux rester sur **Java 17** pour un build Android stable.

## Commandes Flutter

```bash
cd /home/hamid/Documents/Migration/SDK_V2.10.0/DiscoveryAPP/mobile_flutter
flutter pub get
flutter analyze
flutter doctor -v
flutter build apk --debug
flutter build apk --release
```

APK attendues :

- debug : `build/app/outputs/flutter-apk/app-debug.apk`
- release : `build/app/outputs/flutter-apk/app-release.apk`

## Lancer sur téléphone

```bash
flutter run
```

ou :

```bash
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

## Permissions Android

Le manifeste inclut :

- `INTERNET`
- `ACCESS_NETWORK_STATE`
- `ACCESS_WIFI_STATE`
- `CHANGE_WIFI_MULTICAST_STATE`
- `NEARBY_WIFI_DEVICES`

Au premier lancement sur Android récent, autoriser la permission Wi-Fi proche.

## Test fonctionnel recommandé

1. mettre le smartphone ou la tablette sur le même Wi-Fi que :
   - la machine SatBridge
   - la box DVB-NIP de référence
2. lancer l’application
3. lancer un scan
4. vérifier l’apparition de :
   - au moins un service `SatBridge`
   - au moins un service `DVB-NIP`

## Remarques de structure

- package Flutter : `satbridge_discovery`
- Android `applicationId` : `com.satbridge.discovery`
- écran principal : `lib/main.dart`
- activity Android : `android/app/src/main/kotlin/com/satbridge/discovery/MainActivity.kt`
- scanner Android brut : `android/app/src/main/kotlin/com/satbridge/discovery/RawMdnsScanner.kt`

## Si Android Studio demande une régénération Flutter

Depuis le dossier projet :

```bash
flutter create --platforms=android .
flutter pub get
```

Puis remettre si besoin les fichiers custom déjà présents :

- `lib/main.dart`
- `android/app/src/main/AndroidManifest.xml`
- `android/app/build.gradle`
- `android/app/src/main/kotlin/com/satbridge/discovery/MainActivity.kt`
- `android/app/src/main/kotlin/com/satbridge/discovery/RawMdnsScanner.kt`
