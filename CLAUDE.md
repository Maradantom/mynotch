# MyNotch

App Mac (Swift, AppKit + SwiftUI, macOS 14 minimum) qui rend l'encoche utile, dans l'esprit de NotchNook et DynamicLake. Sœur de MyDock : même logo, même façon de publier. Répondre en français, simplement.

## Fichiers

- `installer-mynotch.sh` : tout est dedans. Le code Swift est entre `<<'SWIFT'` et `SWIFT`, l'icône (icns en base64) entre `<<'ICONE'` et `ICONE`. Le script compile puis installe dans `~/Applications/MyNotch.app`.
- `verifier.sh` : vérifie que le Swift compile, sans installer.
- `icone.png` : aperçu du logo. `outils/icone.py` le dessine (`pip install cairocffi`) et crée `MyNotch.icns`, à remettre en base64 dans l'installeur.
- `tests/` : **ne jamais lancer sur le Mac de Tom.** Ces scripts sont faits pour un Mac jetable de GitHub : ils modifient les autorisations système, les réglages de l'app et pilotent la souris.

## Travailler

1. Modifier le Swift dans `installer-mynotch.sh`.
2. `bash verifier.sh`
3. `bash installer-mynotch.sh` : installe et relance la version locale. Essayer vraiment le changement et regarder le rendu.
4. Pour publier, quand Tom le demande : augmenter `BUILD` (entier, +1) et `VERSION` (1.5, 1.6…) en haut du script, puis commit et push sur `main`.

**Un push sur `main` est une mise en ligne** : chaque MyNotch installé télécharge ce fichier et s'installe tout seul si `BUILD` a augmenté. Ne jamais pousser une version qui n'a pas été compilée et essayée.

Pour tester sur d'autres versions de macOS, pousser sur une branche : GitHub compile et essaie sur macOS 15 et 27 (`.github/workflows/compiler.yml`). La file d'attente peut être longue. Mettre `[skip ci]` dans le message d'un push sur `main`.

## Règles de design (demandées par Tom)

- À la taille de base, même écart sur le côté et en bas.
- Arrondi extérieur = arrondi intérieur + marge. Exemple : pochette 6 + marge 4 = encoche 10. Tout passe par `Design`, `NotchModel.margin`, `innerRadius`, `closedInset` et `closedArtRadius`.
- Notifications façon Dynamic Island : détachées de l'encoche, elles flottent dessous.
- Ne pas changer le design au-delà de ce qui est demandé.

## Contraintes

- Compilation avec les outils en ligne de commande seuls, sans Xcode complet : **pas de `@State`** (c'est une macro introuvable dans ce cas), ni `#Preview` ou `@Entry`. Mettre l'état dans un `ObservableObject`.
- Garder la ligne `# FIN-MYNOTCH` : l'app s'en sert pour vérifier que le téléchargement est complet.
- L'identifiant `local.mynotch.app` et l'exigence de signature ne doivent pas changer, sinon macOS redemande toutes les autorisations.
- Nouveau réglage d'apparence : l'ajouter à `Look` **et** à son `init(from:)` avec `decodeIfPresent`, sinon les réglages de Tom sont effacés.
- Verre (`GlassView`) : ni masque, ni opacité, ni ombre sur ses parents, sinon il devient noir.
- Textes en français seulement pour l'instant.

## Comment ça marche

- **AppDelegate** : fenêtre, souris, réglages, liens entre les données et l'affichage. Le panneau laisse passer les clics (`ignoresMouseEvents`) sauf quand la souris est sur l'encoche ou sur une notification.
- **NotchModel** : état ouvert ou fermé, onglet, tailles. `live` choisit ce que montre l'encoche fermée.
- **RootView / ClosedView / OpenView / IslandView** : encoche, ses deux états et la notification. `NotchFill` dessine la couleur, la transparence et l'effet liquide.
- **MusicCenter** : un petit script `osascript` lit le titre en cours toutes les secondes par une fonction privée (`MRNowPlayingRequest`), car macOS la refuse aux apps depuis la 15.4. Spotify et Musique envoient aussi des annonces, reçues avec `.deliverImmediately`. Pochette : macOS, sinon Spotify, Apple, Deezer.
- **Inbox** : lit la bannière du centre de notifications par l'accessibilité, la déplace hors de l'écran et la remplace par une carte. Ne touche qu'aux fenêtres `AXSystemDialog` : les autres sont les widgets du bureau. `restore()` remet la bannière à sa place.
  - Ranger (geste vers le haut ou la droite, bouton « Ranger ») : la carte part, l'alerte reste chez Apple. Son identifiant va dans `dismissed` pour qu'elle ne revienne pas.
  - Clic sur l'horloge (`clicked`) : la fenêtre d'Apple reprend sa place, sinon une alerte rangée resterait invisible dans le centre de notifications.
  - `defaults read local.mynotch.app notificationReport` : structure de la dernière notification (noms et longueurs des textes, jamais le contenu).
- **DropZone** : zone de dépôt sous l'encoche. Depuis macOS 27, glisser un fichier contre le haut de l'écran ouvre Mission Control : ne jamais obliger à toucher le bord.
- **MediaKeys** : remplace les affichages volume et luminosité, en option.
- **Shelf, Clipboard, Notes, Launcher, Weather, Agenda, Countdown, SystemStats** : un objet par onglet.
- **Updater** : recherche à l'ouverture puis toutes les heures.

## Diagnostic

- Dernière installation automatique : `~/Library/Logs/MyNotch.log`
- Notifications : `log show --last 10m --predicate 'process == "MyNotch" AND eventMessage CONTAINS "MyNotch"'`
- Réglages : `defaults read local.mynotch.app`

## À essayer en priorité (jamais vérifié sur le Mac de Tom)

- Alignement avec la vraie encoche, fermée puis ouverte.
- Pochettes et couleurs avec Spotify et SoundCloud, sur plusieurs morceaux, sans repasser par l'app de musique.
- Animation de la notification qui sort comme une goutte, geste à deux doigts pour la ranger (testé à la souris seulement).
- Notifications de Mail, Messages et WhatsApp : icône, texte, clic. Appels FaceTime et iPhone : les boutons proposés.
- Curseurs couleur, transparence et effet liquide dans les Réglages.
- Glisser de fichiers, AirDrop, conversion d'images, sorties audio, Bluetooth, alertes de calendrier, pipette, mise à jour automatique.
- Texte un peu moins net quand la taille dépasse 100 % (`scaleEffect`).
