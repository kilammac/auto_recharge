import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';
import 'dart:io';
import 'dart:convert';
import 'dart:async';

// Point d'entrée de l'application
void main() {
  runApp(const MyApp()); // Lance l'application avec le widget racine MyApp
}

// Widget racine de l'application
class MyApp extends StatelessWidget {
  const MyApp({super.key}); // Constructeur avec clé optionnelle

  @override
  Widget build(BuildContext context) {
    // Configuration de l'application Material Design
    return MaterialApp(
      title: 'Auto Recharge', // Titre de l'application
      theme: ThemeData(primarySwatch: Colors.blue, useMaterial3: true), // Thème bleu avec Material 3
      home: const AutoRechargeScreen(), // Écran d'accueil
    );
  }
}

// Structure de données représentant un code de recharge
class RechargeCode {
  final String code; // Le code de recharge lui-même
  bool isUsed; // Indique si le code a été traité
  bool isSuccess; // Indique si la recharge a réussi
  String? response; // La réponse USSD reçue
  DateTime? processedAt; // La date et l'heure du traitement

  // Constructeur avec paramètres nommés
  RechargeCode({
    required this.code,
    this.isUsed = false, // Par défaut non utilisé
    this.isSuccess = false, // Par défaut échec (ou pas encore réussi)
    this.response,
    this.processedAt,
  });

  // Convertit l'objet en JSON pour la sauvegarde locale
  Map<String, dynamic> toJson() => {
    'code': code,
    'isUsed': isUsed,
    'isSuccess': isSuccess,
    'response': response,
    'processedAt': processedAt?.toIso8601String(), // Conversion de la date en chaîne ISO
  };

  // Crée un objet depuis un JSON (chargement depuis la sauvegarde)
  factory RechargeCode.fromJson(Map<String, dynamic> json) {
    return RechargeCode(
      code: json['code'],
      isUsed: json['isUsed'] ?? false,
      isSuccess: json['isSuccess'] ?? false,
      response: json['response'],
      processedAt: json['processedAt'] != null
          ? DateTime.parse(json['processedAt']) // Parse la date si elle existe
          : null,
    );
  }
}

// Écran principal de l'application (StatefulWidget pour gérer l'état dynamiquet)
class AutoRechargeScreen extends StatefulWidget {
  const AutoRechargeScreen({super.key});

  @override
  State<AutoRechargeScreen> createState() => _AutoRechargeScreenState(); // Crée l'état associé
}

// Classe d'état pour l'écran principal
class _AutoRechargeScreenState extends State<AutoRechargeScreen> {
  // Canal de communication avec le code natif (Android)
  static const platform = MethodChannel('recharge_channel');

  List<RechargeCode> codes = []; // Liste des codes chargés
  bool isProcessing = false; // Indique si un traitement par lot est en cours
  bool isPaused = false; // Indique si le traitement est en pause
  int currentIndex = -1; // Index du code actuellement traité dans la liste
  String currentStatus = ''; // Message de statut affiché à l'utilisateur
  String ussdFormat = '*222*CODE#'; // Format du code USSD (CODE sera remplacé)
  int delaySeconds = 5; // Délai d'attente entre deux codes en secondes
  bool accessibilityEnabled = false; // État du service d'accessibilité Android

  // Variables pour les statistiques
  int successCount = 0; // Nombre de succès
  int failedCount = 0; // Nombre d'échecs
  int remainingCount = 0; // Nombre de codes restants

  Timer? _processTimer; // Timer pour le délai entre les codes
  Timer? _responseTimer; // Timer pour le timeout de réponse USSD
  final _formatController = TextEditingController(text: '*222*CODE#'); // Contrôleur pour le champ format
  final _delayController = TextEditingController(text: '5'); // Contrôleur pour le champ délai
  int responseTimeoutSeconds = 30; // Temps max d'attente d'une réponse USSD
  int selectedSimSlot = -1; // Slot SIM sélectionné : -1 = défaut, 0 = SIM1, 1 = SIM2

  // Méthode appelée à l'initialisation du widget
  @override
  void initState() {
    super.initState();
    _checkPermissions(); // Vérifie et demande les permissions nécessaires
    _setupMethodCallHandler(); // Configure l'écoute des messages venant d'Android
    _loadSavedState(); // Restore l'état précédent de l'application
    
    // Ajoute un écouteur pour mettre à jour le format USSD quand le texte change
    _formatController.addListener(() {
      ussdFormat = _formatController.text;
    });
    
    // Ajoute un écouteur pour mettre à jour le délai quand le texte change
    _delayController.addListener(() {
      delaySeconds = int.tryParse(_delayController.text) ?? 5; // Par défaut 5s si invalide
    });
  }

  // Méthode appelée lors de la destruction du widget
  @override
  void dispose() {
    _processTimer?.cancel(); // Annule le timer de traitement pour éviter les fuites
    _responseTimer?.cancel(); // Annule le timer de réponse
    _formatController.dispose(); // Libère le contrôleur de texte
    _delayController.dispose(); // Libère le contrôleur de texte
    super.dispose();
  }

  // Configure la réception des messages depuis la partie native Android
  void _setupMethodCallHandler() {
    platform.setMethodCallHandler((call) async {
      // Si la méthode appelée est 'rechargeResponse', c'est une réponse USSD
      if (call.method == 'rechargeResponse') {
        final data = Map<String, dynamic>.from(call.arguments);
        _handleRechargeResponse(
          data['code'] as String, // Le code concerné
          data['response'] as String, // Le message de réponse
          data['success'] as bool, // Le statut succès/échec
        );
      }
    });
  }

  // Vérifie et demande les permissions Android
  Future<void> _checkPermissions() async {
    await Permission.phone.request(); // Permission pour passer des appels (USSD)
    await Permission.storage.request(); // Permission pour lire/écrire des fichiers

    accessibilityEnabled = await _checkAccessibilityService(); // Vérifie si le service d'accessibilité est actif
    // Si le service n'est pas activé, propose à l'utilisateur de l'activer
    if (!accessibilityEnabled && mounted) {
      _showAccessibilityDialog();
    }
    setState(() {}); // Met à jour l'interface
  }

  // Appelle le code natif pour vérifier si le service d'accessibilité est activé
  Future<bool> _checkAccessibilityService() async {
    try {
      final result = await platform.invokeMethod('checkAccessibility');
      return result as bool;
    } catch (e) {
      return false; // En cas d'erreur, suppose désactivé
    }
  }

  // Affiche une boîte de dialogue demandant l'activation de l'accessibilité
  void _showAccessibilityDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Service d\'accessibilité requis'),
        content: const Text(
          'Pour lire automatiquement les réponses USSD, '
          'activez le service d\'accessibilité.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context), // Ferme le dialogue
            child: const Text('Plus tard'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context); // Ferme le dialogue
              await platform.invokeMethod('openAccessibilitySettings'); // Ouvre les paramètres Android
            },
            child: const Text('Activer'),
          ),
        ],
      ),
    );
  }

  // Ouvre un sélecteur de fichier pour charger une liste de codes
  Future<void> _loadFile() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt'], // Filtre uniquement les fichiers .txt
    );

    if (result != null) {
      File file = File(result.files.single.path!); // Récupère le fichier
      List<String> lines = await file.readAsLines(); // Lit les lignes du fichier

      setState(() {
        // Transforme les lignes en objets RechargeCode, en ignorant les vides
        codes = lines
            .where((line) => line.trim().isNotEmpty)
            .map((line) => RechargeCode(code: line.trim()))
            .toList();

        _updateStatistics(); // Met à jour les compteurs
      });

      await _saveState(); // Sauvegarde la nouvelle liste
    }
  }

  // Charge l'état sauvegardé (codes et préférences) depuis les SharedPreferences
  Future<void> _loadSavedState() async {
    final prefs = await SharedPreferences.getInstance();
    final savedData = prefs.getString('recharge_codes');

    if (savedData != null) {
      final List<dynamic> jsonList = json.decode(savedData);
      setState(() {
        // Reconstruit la liste des codes depuis le JSON
        codes = jsonList.map((json) => RechargeCode.fromJson(json)).toList();
        _updateStatistics();
      });
    }

    // Charge les paramètres utilisateur ou utilise les valeurs par défaut
    ussdFormat = prefs.getString('ussd_format') ?? '*222*CODE#';
    delaySeconds = prefs.getInt('delay_seconds') ?? 5;
    _formatController.text = ussdFormat;
    _delayController.text = delaySeconds.toString();
  }

  // Sauvegarde l'état actuel (codes et préférences)
  Future<void> _saveState() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = codes.map((code) => code.toJson()).toList(); // Convertit en JSON
    await prefs.setString('recharge_codes', json.encode(jsonList)); // Sauvegarde la liste
    await prefs.setString('ussd_format', ussdFormat); // Sauvegarde le format
    await prefs.setInt('delay_seconds', delaySeconds); // Sauvegarde le délai
  }

  // Recalcule les statistiques (succès, échecs, restants)
  void _updateStatistics() {
    successCount = codes.where((c) => c.isSuccess).length;
    failedCount = codes.where((c) => c.isUsed && !c.isSuccess).length;
    remainingCount = codes.where((c) => !c.isUsed).length;
  }

  // Démarre le processus de traitement des codes
  Future<void> _startProcessing() async {
    if (codes.isEmpty) {
      _showMessage('Aucun code à traiter');
      return;
    }

    setState(() {
      isProcessing = true;
      isPaused = false;
      currentStatus = 'Démarrage...';
    });

    // Cherche le premier code non utilisé dans la liste
    for (int i = 0; i < codes.length; i++) {
      if (!codes[i].isUsed) {
        currentIndex = i;
        break;
      }
    }

    // Si tous les codes sont déjà utilisés
    if (currentIndex == -1) {
      _showMessage('Tous les codes ont été traités');
      setState(() {
        isProcessing = false;
      });
      return;
    }

    _processNextCode(); // Lance le traitement du premier code trouvé
  }

  // Traite le code suivant dans la liste
  void _processNextCode() {
    // Vérifie si on doit arrêter le traitement (fin de liste, pause, arrêt manuel)
    if (!isProcessing || isPaused || currentIndex >= codes.length) {
      setState(() {
        isProcessing = false;
        currentStatus = isPaused ? 'En pause' : 'Terminé';
      });
      return;
    }

    // Avance jusqu'au prochain code non utilisé (cas où on aurait sauté des codes manuellement)
    while (currentIndex < codes.length && codes[currentIndex].isUsed) {
      currentIndex++;
    }

    // Vérifie si on a dépassé la fin de la liste
    if (currentIndex >= codes.length) {
      setState(() {
        isProcessing = false;
        currentStatus = 'Tous les codes traités';
      });
      _showMessage('Traitement terminé!');
      return;
    }

    setState(() {
      currentStatus = 'Traitement du code ${currentIndex + 1}/${codes.length}';
    });

    // Exécute le code USSD actuel
    _executeRecharge(codes[currentIndex].code);
  }

  // Appelle le code natif pour lancer l'appel USSD
  Future<void> _executeRecharge(String code) async {
    try {
      await platform.invokeMethod('executeRecharge', {
        'code': code,
        'format': ussdFormat,
        'simSlot': selectedSimSlot, // Envoie le slot SIM choisi
      });

      // Démarrer le timer de timeout pour la réponse
      _responseTimer?.cancel(); // Annule tout timeout précédent
      _responseTimer = Timer(Duration(seconds: responseTimeoutSeconds), () {
        // En cas de timeout (aucune réponse détectée)
        if (mounted && isProcessing) {
          print('Timeout: Aucune réponse reçue pour le code $code');
          _handleRechargeResponse(
            code,
            'Timeout: Aucune réponse reçue après ${responseTimeoutSeconds}s',
            false,
          );
        }
      });
    } catch (e) {
      print('Erreur: $e');
      _handleRechargeResponse(code, 'Erreur: $e', false); // Gestion erreur d'appel
    }
  }

  // Gère la réception d'une réponse USSD (succès, échec, ou timeout)
  void _handleRechargeResponse(String code, String response, bool success) {
    // Annuler le timer de timeout car on a reçu une réponse (ou constaté le timeout)
    _responseTimer?.cancel();

    setState(() {
      // Met à jour l'objet RechargeCode correspondant dans la liste
      for (var rechargeCode in codes) {
        if (rechargeCode.code == code) {
          rechargeCode.isUsed = true;
          rechargeCode.isSuccess = success;
          rechargeCode.response = response;
          rechargeCode.processedAt = DateTime.now();
          break;
        }
      }

      _updateStatistics(); // Met à jour les stats
    });

    // Sauvegarder l'état après chaque modification
    _saveState();

    // Continuer avec le prochain code si le traitement est toujours actif
    if (isProcessing && !isPaused) {
      currentIndex++; // Passe à l'index logique suivant
      currentStatus = 'Attente de $delaySeconds secondes...';

      // IMPORTANT: Annuler le timer précédent pour éviter les exécutions multiples
      _processTimer?.cancel();

      // Programme le prochain appel après le délai configuré
      _processTimer = Timer(Duration(seconds: delaySeconds), () {
        if (mounted) {
          _processNextCode();
        }
      });
    }
  }

  // Met le traitement en pause
  void _pauseProcessing() {
    setState(() {
      isPaused = true;
      currentStatus = 'En pause';
    });
    _processTimer?.cancel(); // Arrête l'attente du prochain code
    _responseTimer?.cancel(); // Arrête l'attente de réponse
  }

  // Reprend le traitement après une pause
  void _resumeProcessing() {
    setState(() {
      isPaused = false;
    });
    _processNextCode(); // Relance immédiatement
  }

  // Arrête complètement le traitement
  void _stopProcessing() {
    setState(() {
      isProcessing = false;
      isPaused = false;
      currentStatus = 'Arrêté';
      currentIndex = -1; // Réinitialise l'index
    });
    _processTimer?.cancel();
    _responseTimer?.cancel();
  }

  // Exporte les résultats dans un fichier texte
  Future<void> _exportResults() async {
    if (codes.isEmpty) return;

    final directory = await getApplicationDocumentsDirectory();
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    final file = File('${directory.path}/recharge_results_$timestamp.txt');

    final buffer = StringBuffer();
    // En-tête du rapport
    buffer.writeln('Rapport de recharge - $timestamp');
    buffer.writeln('=' * 50);
    buffer.writeln('Total: ${codes.length} codes');
    buffer.writeln('Succès: $successCount');
    buffer.writeln('Échecs: $failedCount');
    buffer.writeln('Restants: $remainingCount');
    buffer.writeln('=' * 50);
    buffer.writeln();

    // Détail par code
    for (var code in codes) {
      buffer.writeln('Code: ${code.code}');
      buffer.writeln(
        'Statut: ${code.isUsed ? (code.isSuccess ? "✓ Succès" : "✗ Échec") : "- Non traité"}',
      );
      if (code.response != null) {
        buffer.writeln('Réponse: ${code.response}');
      }
      if (code.processedAt != null) {
        buffer.writeln(
          'Traité le: ${DateFormat('dd/MM/yyyy HH:mm:ss').format(code.processedAt!)}',
        );
      }
      buffer.writeln('-' * 30);
    }

    await file.writeAsString(buffer.toString()); // Écriture fichier

    _showMessage('Rapport exporté: ${file.path}'); // Confirmation
  }

  // Affiche un message temporaire (SnackBar) en bas de l'écran
  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  // Efface toute la liste et les données
  void _clearAll() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirmer'),
        content: const Text('Voulez-vous vraiment effacer tous les codes?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              setState(() {
                codes.clear();
                currentIndex = -1;
                _updateStatistics();
              });
              await _saveState(); // Sauvegarde l'état vide
            },
            child: const Text('Effacer'),
          ),
        ],
      ),
    );
  }

  // Gestion du bouton retour (Back) d'Android
  Future<bool> _onWillPop() async {
    if (isProcessing) {
      // Si traitement en cours, demande confirmation et avertit de l'arrêt
      final result = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Traitement en cours'),
          content: const Text(
            'Un traitement est en cours. Voulez-vous vraiment quitter l\'application? '
            'Le traitement sera arrêté.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Continuer'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: const Text('Quitter'),
            ),
          ],
        ),
      );
      return result ?? false;
    } else {
      // Confirmation simple pour quitter
      final result = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Quitter l\'application'),
          content: const Text('Voulez-vous vraiment quitter l\'application?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Quitter'),
            ),
          ],
        ),
      );
      return result ?? false;
    }
  }

  // Construction de l'interface utilisateur
  @override
  Widget build(BuildContext context) {
    // Intercepte le geste de retour système
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;

        final shouldPop = await _onWillPop();
        if (shouldPop && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Auto Recharge USSD'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
          actions: [
            IconButton(
              icon: const Icon(Icons.save_alt), // Icône export
              onPressed: codes.isEmpty ? null : _exportResults,
              tooltip: 'Exporter le rapport',
            ),
            IconButton(
              icon: const Icon(Icons.delete_forever), // Icône suppression
              onPressed: codes.isEmpty ? null : _clearAll,
              tooltip: 'Effacer tout',
            ),
          ],
        ),
        body: Column(
          children: [
            // Barre d'état du service d'accessibilité
            Container(
              padding: const EdgeInsets.all(16),
              color: accessibilityEnabled
                  ? Colors.green[50]
                  : Colors.orange[50], // Couleur selon état
              child: Row(
                children: [
                  Icon(
                    accessibilityEnabled ? Icons.check_circle : Icons.warning,
                    color: accessibilityEnabled ? Colors.green : Colors.orange,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      accessibilityEnabled
                          ? 'Service actif - $currentStatus'
                          : 'Service inactif',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  // Bouton pour activer si inactif
                  if (!accessibilityEnabled)
                    TextButton(
                      onPressed: () async {
                        await platform.invokeMethod(
                          'openAccessibilitySettings',
                        );
                        accessibilityEnabled =
                            await _checkAccessibilityService();
                        setState(() {});
                      },
                      child: const Text('Activer'),
                    ),
                ],
              ),
            ),

            // Section de configuration
            Container(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    children: [
                      // Champ format USSD
                      Expanded(
                        child: TextField(
                          controller: _formatController,
                          decoration: const InputDecoration(
                            labelText: 'Format USSD',
                            hintText: '*222*CODE#',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Champ délai
                      SizedBox(
                        width: 100,
                        child: TextField(
                          controller: _delayController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Délai (s)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  // Section de sélection SIM
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Text(
                        "SIM :",
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(width: 16),

                      // Bouton pour SIM1
                      ChoiceChip(
                        label: const Text("SIM1"),
                        selected: selectedSimSlot == 0,
                        onSelected: (selected) {
                          setState(() {
                            selectedSimSlot = selected ? 0 : -1;
                          });
                        },
                      ),

                      const SizedBox(width: 8),

                      // Bouton pour SIM2
                      ChoiceChip(
                        label: const Text("SIM2"),
                        selected: selectedSimSlot == 1,
                        onSelected: (selected) {
                          setState(() {
                            selectedSimSlot = selected ? 1 : -1;
                          });
                        },
                      ),

                      const SizedBox(width: 8),

                      // Bouton pour Défaut (choix système)
                      ChoiceChip(
                        label: const Text("Défaut"),
                        selected: selectedSimSlot == -1,
                        onSelected: (selected) {
                          setState(() {
                            selectedSimSlot = -1;
                          });
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Cartes de statistiques
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _buildStatCard('Total', codes.length, Colors.blue),
                  _buildStatCard('Succès', successCount, Colors.green),
                  _buildStatCard('Échecs', failedCount, Colors.red),
                  _buildStatCard('Restants', remainingCount, Colors.orange),
                ],
              ),
            ),

            // Boutons de contrôle (Charger, Démarrer, Pause, Arrêter)
            Container(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton.icon(
                    onPressed: isProcessing ? null : _loadFile,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Charger'),
                  ),
                  if (!isProcessing) ...[
                    ElevatedButton.icon(
                      onPressed: codes.isEmpty || remainingCount == 0
                          ? null
                          : _startProcessing,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Démarrer'),
                    ),
                  ] else ...[
                    if (!isPaused)
                      ElevatedButton.icon(
                        onPressed: _pauseProcessing,
                        icon: const Icon(Icons.pause),
                        label: const Text('Pause'),
                      )
                    else
                      ElevatedButton.icon(
                        onPressed: _resumeProcessing,
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Reprendre'),
                      ),
                    ElevatedButton.icon(
                      onPressed: _stopProcessing,
                      icon: const Icon(Icons.stop),
                      label: const Text('Arrêter'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // Liste visuelle des codes
            Expanded(
              child: codes.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.upload_file,
                            size: 64,
                            color: Colors.grey[400],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Chargez un fichier texte\ncontenant les codes de recharge',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey[600]),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: codes.length,
                      itemBuilder: (context, index) {
                        final code = codes[index];
                        final isCurrentlyProcessing =
                            isProcessing && currentIndex == index;

                        return Card(
                          elevation: isCurrentlyProcessing ? 4 : 1,
                          color: isCurrentlyProcessing
                              ? Colors.blue[50]
                              : code.isUsed
                              ? (code.isSuccess
                                    ? Colors.green[50]
                                    : Colors.red[50])
                              : null,
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: code.isUsed
                                  ? (code.isSuccess ? Colors.green : Colors.red)
                                  : Colors.grey,
                              child: Icon(
                                code.isUsed
                                    ? (code.isSuccess
                                          ? Icons.check
                                          : Icons.close)
                                    : Icons.hourglass_empty,
                                color: Colors.white,
                                size: 20,
                              ),
                            ),
                            title: Text(
                              code.code,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: isCurrentlyProcessing
                                    ? FontWeight.bold
                                    : null,
                                decoration: code.isUsed
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            subtitle: code.isUsed
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (code.response != null)
                                        Text(
                                          code.response!.length > 50
                                              ? '${code.response!.substring(0, 50)}...'
                                              : code.response!,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                    ],
                                  )
                                : null,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // Widget utilitaire pour créer une carte de statistique
  Widget _buildStatCard(String label, int count, Color color) {
    return Column(
      children: [
        Text(
          count.toString(),
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}
