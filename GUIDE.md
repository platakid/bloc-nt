# Bloc 1.1 pour iPhone · version expérimentale

## Avant toute donnée importante

Ce projet Swift nécessite un iPhone sous iOS 26 ou ultérieur avec Face ID configuré et un Mac de compilation sous macOS 26 ou ultérieur. Il ne contient aucune clé utilisateur. Ne mets jamais une clé, une photo, une note ou ton dossier de sauvegarde dans GitHub, Codemagic ou un message. La sécurité du binaire dépend aussi du code, du service de compilation et de l’outil de signature. N’installe que des versions de confiance.

1. Extrais les fichiers du projet à la racine d’un dépôt privé. Dans Codemagic, sélectionne le workflow Bloc 1.1 - iPhone. Il compile le binaire iPhone, exige la réussite de Verification.swift sur Mac puis produit Bloc-1.1-unsigned.ipa. Signe-le avec ton outil habituel. Conserve le même identifiant de signature si possible.
2. Conserve une copie de l’IPA non signée pour pouvoir la signer à nouveau. L’app place aussi les sources de reconstruction dans GHST-Source-1-1.zip dans le dossier externe. C’est une archive de code public en clair, sans contenu personnel ni clé. Ce code révèle l’existence et le mécanisme du coffre. Vérifie son origine avant de le réutiliser. Le générateur de clé reste séparé.
3. Déconnecte totalement un ordinateur de confiance et ouvre Cle-hors-ligne.html dans un navigateur à jour, sans extension. Débranche aussi Ethernet. Clique une seule fois. Recopie les 16 groupes de quatre symboles de gauche à droite, ligne après ligne, sur deux papiers. Vérifie puis efface l’affichage. Évite toute photo, tout stockage synchronisé et tout presse-papiers. La page n’a aucun enregistrement applicatif. Un appareil compromis, la mémoire du navigateur ou un enregistrement d’écran peuvent néanmoins exposer la clé. Ne remplace jamais la clé par une phrase personnelle.
4. Autre méthode sans ordinateur. Lance une pièce équilibrée 256 fois indépendamment. Note pile = 1 et face = 0. Par groupe de quatre bits, écris un caractère en suivant ce tableau, sans inverser les bits.

| Bits | Hex | Bits | Hex | Bits | Hex | Bits | Hex |
|---|---|---|---|---|---|---|---|
|0000|0|0100|4|1000|8|1100|C|
|0001|1|0101|5|1001|9|1101|D|
|0010|2|0110|6|1010|A|1110|E|
|0011|3|0111|7|1011|B|1111|F|

Utilise une seule méthode. Aucune clé ne peut être récupérée auprès du développeur.

## Accès et sauvegarde

Dans Fichiers, crée un dossier vide directement sous Sur mon iPhone, hors de tout dossier associé à une app. Évite iCloud Drive et les fournisseurs tiers. Bloc refuse les dossiers iCloud signalés comme tels et son propre conteneur, mais ne peut pas garantir le stockage local d’un fournisseur tiers. Les deux copies prennent au moins deux fois le volume des contenus. Prévois de la marge.

- Dans Bloc, crée une nouvelle note vide et saisis exactement dumpUNLOCK0715 puis un espace ordinaire. Le déclencheur ne constitue pas un secret cryptographique. Face ID doit réussir avant l’affichage du formulaire. Aucun bouton de remplacement par code système. Si iOS a désactivé la biométrie, remets Face ID en état dans iOS puis recommence.
- Choisis Créer mon coffre, puis le dossier vide. Les deux champs de clé apparaissent après validation du dossier. Saisis les 64 caractères et confirme. Tu peux garder l’iPhone hors ligne. La clé est requise à chaque réouverture du coffre. L’app ne la garde pas dans le trousseau. Le passage en arrière-plan verrouille l’accès et peut abandonner un brouillon ou interrompre un ajout.
- Importe une photo, une vidéo ou une note de test. Laisse l’app ouverte jusqu’à confirmation. Les notes privées sont des entrées individuelles. Les fichiers texte utilisent UTF-8. Les lecteurs prennent en charge les formats lisibles par iOS. L’aperçu des images et textes est limité à 100 Mo. Une Live Photo peut être importée comme image fixe. Les originaux dans Photos ou Fichiers restent en place, avec leurs propres sauvegardes et métadonnées. Photos peut demander Internet pour télécharger un original depuis iCloud.
- Lance Vérifier les deux copies. Chaque ajout validé écrit un fichier chiffré local et externe, relit la copie externe et met à jour l’index authentifié. La vérification complète relit tous les fichiers. Il n’y a pas de service permanent en arrière-plan. Après une interruption, contrôle le dossier avant de supprimer les originaux. Une suppression dans le coffre concerne les deux copies. Des fichiers chiffrés orphelins peuvent rester après une interruption. Aucune garantie d’effacement physique.
- Les notes ordinaires, accessibles sans Face ID, restent séparées du coffre. Elles sont chiffrées localement avec une clé propre au trousseau de cet appareil et ne sont pas restaurées par la clé du coffre. Mets tout contenu important dans le coffre privé.
- Les deux copies partagent le même téléphone. Conserve en plus une copie du dossier complet sur un support indépendant, séparé de la clé. La sauvegarde ne masque pas le volume, le nombre ou les dates des fichiers. Elle ne protège pas contre le remplacement complet par une ancienne version valide.

## Exercice de restauration obligatoire avant usage réel

Ferme le coffre. Duplique le dossier externe en entier dans Fichiers. Utilise une autre installation signée avec un identifiant différent pour éviter de supprimer la première. Refais le déclencheur et Face ID. Sélectionne Ouvrir ou restaurer, le dossier dupliqué puis la clé. Ouvre la photo, lis la vidéo et relis la note. Contrôle les deux copies. Essaie une mauvaise clé et un refus Face ID. N’efface jamais ton unique sauvegarde pour tester.

Après expiration de la signature, garde toutes les copies. Signe de nouveau l’IPA ou reconstruis-la depuis une archive de confiance. Dans l’app neuve, reprends le même parcours de restauration. Il faut le dossier complet avec vault.ghst, index.ghst et tous les fichiers .box. Ne mets jamais tes données privées dans l’IPA. Une clé perdue, un index manquant ou des objets altérés peuvent rendre la récupération impossible.

## Limites et cryptographie

ML-KEM-768 via CryptoKit établit un secret partagé. Le secret de récupération de 256 bits protège la représentation privée du KEM avec AES-256-GCM et contribue aussi à la dérivation de la clé maîtresse par HKDF-SHA-256. L’index chiffré comprend les titres, identifiants, types et tailles. Chaque objet a une clé dérivée distincte et des blocs AES-GCM de 1 Mio avec nonces aléatoires, authentifiant l’identifiant, la taille et la position. Les aperçus utilisent la mémoire. Le système peut créer des données temporaires, notamment pour Photos. Le code du programme, les métadonnées techniques, le signet d’accès au dossier et l’enveloppe chiffrée ne sont pas secrets.

Face ID contrôle le parcours dans l’app. La restauration indépendante permet à quiconque détient le dossier et la clé de déchiffrer le contenu avec un autre programme, sans Face ID. Tout visage accepté par iOS peut franchir la première étape. La discrétion du bloc-notes ne cache ni les fichiers dans Fichiers ni l’app dans les réglages. Aucun audit indépendant, aucune certification du logiciel, aucune garantie absolue contre l’IA, un appareil compromis ou une future découverte cryptographique.
