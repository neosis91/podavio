# Signature Android (release)

Sans keystore release, Gradle signe les APK en **debug** : une mise à jour
in-place échoue avec `INSTALL_FAILED_UPDATE_INCOMPATIBLE` dès que la
signature change.

## Une seule fois — créer le keystore

Sur une machine de confiance (JDK + `openssl`) :

```bash
chmod +x tool/ci/create_android_keystore.sh
tool/ci/create_android_keystore.sh
```

Ça génère (gitignorés) :

- `android/upload-keystore.jks`
- `android/key.properties`

et l’empreinte SHA-256.

L’action GitHub lit ces fichiers sous forme de secrets. Sans eux, les APK de la release ne sont pas signés.

**Sauvegarde hors Git** le `.jks` et les mots de passe (coffre / gestionnaire).
Si tu perds le keystore, tu ne pourras plus mettre à jour l’app installée avec
la même identité de signature (désinstall / réinstall obligatoire).

## Release

La fusion d’une pull request dans `develop` rassemble les fragments du journal. La fusion de `develop` dans `main` compile Android, Windows et Linux, puis les joint à la release GitHub.

L’action **Beta** se lance à la main depuis l’onglet Actions. Le formulaire choisit une cible : Android arm64, armeabi-v7a, x86_64, l’APK universel, Wear OS, Linux ou Windows, et une ref (branche, tag ou commit ; `develop` par défaut). Elle compile cette cible sur la ref choisie. Le fichier se télécharge dans les artefacts du run, pendant 90 jours, et n’apparaît pas dans les releases. Linux joint l’archive et le paquet Debian, Windows l’installateur et le zip. L’application installée ne propose que la release stable. La version stable suivante remplace la bêta.

## Migration depuis les APK debug

Les installs déjà signées en debug **ne se mettront pas à jour** avec le premier
APK release. Les utilisateurs doivent désinstaller puis réinstaller une fois.
Ensuite, les mises à jour signées avec le même keystore fonctionneront.

## Vérifier un APK

```bash
# Empreinte du keystore
keytool -list -v -keystore android/upload-keystore.jks

# Empreinte de l’APK (apksigner dans le build-tools Android SDK)
apksigner verify --print-certs dist/android/podavio-*-android-universal.apk
```

Les SHA-256 doivent correspondre.
