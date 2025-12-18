package com.example.auto_recharge

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import android.util.Log

// Service d'accessibilité principal pour interagir avec les dialogues USSD
// Hérite de AccessibilityService pour écouter les événements système
class RechargeAccessibilityService : AccessibilityService() {
    
    // Objet compagnon pour stocker des variables statiques accessibles globalement
    companion object {
        var instance: RechargeAccessibilityService? = null // Instance singleton du service
        var methodChannel: MethodChannel? = null  // Canal pour communiquer avec l'application Flutter
        private const val TAG = "RechargeAccessibility" // Tag pour les logs de débogage
        var isWaitingForResponse = false  // Drapeau indiquant si on attend une réponse USSD
        var currentCode: String = "" // Stocke le code USSD en cours de traitement
    }
    
    // Méthode appelée quand le service est connecté au système
    override fun onServiceConnected() {
        super.onServiceConnected() // Appel à la méthode parente
        instance = this // Initialise l'instance singleton
        
         // Configuration des paramètres du service d'accessibilité 
        val info = AccessibilityServiceInfo().apply {
               // Définit les types d'événements à écouter : changement d'état ou de contenu de fenêtre
            eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or 
                        AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
               
               // Liste des noms de paquets (applications) à surveiller (appels, composeurs, services système)
            packageNames = arrayOf(
                "com.android.phone", // Téléphone Android standard
                "com.transsion.phonemanager", // Gestionnaire de téléphone Transsion (Tecno/Infinix)
                "com.tecno.phoneservice", // Service téléphone Tecno
                "com.android.dialer", // Composeur Android
                "com.google.android.dialer", // Composeur Google
                "com.samsung.android.dialer", // Composeur Samsung
                "com.samsung.android.telecom", // Télécom Samsung
                "com.huawei.contacts", // Contacts Huawei
                "com.miui.securitycenter", // Sécurité MIUI (Xiaomi)
                "com.xiaomi.phone", // Téléphone Xiaomi
                "com.oppo.dialer" // Composeur Oppo
            )
            // Type de retour d'information générique
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            // Délai entre les notifications d'événements (ms)
            notificationTimeout = 100
            // Indicateurs : signaler les IDs de vue et récupérer les fenêtres interactives
            flags = AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
                   AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        }
        serviceInfo = info // Applique la configuration au service
        Log.d(TAG, "Service d'accessibilité connecté") // Log de connexion réussie
    }

    // Méthode appelée à chaque nouvel événement d'accessibilité détecté
    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        // Si on n'attend pas de réponse ou si la source de l'événement est nulle, on arrête
        if (!isWaitingForResponse || event.source == null) return
        
        // Récupère le nom de la classe de la fenêtre (ex: AlertDialog)
        val className = event.className?.toString() ?: ""
         // Récupère le nom du paquet de l'application source (ex: com.android.phone)
        val packageName = event.packageName?.toString() ?: ""
        
        // Log pour le débogage de l'événement reçu
        Log.d(TAG, "Event détecté: $className from $packageName")
        
        // Vérifie si l'événement provient d'une fenêtre de dialogue ou d'une application surveillée
        if (className.contains("AlertDialog") || 
            className.contains("Dialog") ||
            packageName.contains("phone") || 
            packageName.contains("dialer") ||
            packageName.contains("transsion") ||
            packageName.contains("tecno") ||
            packageName.contains("samsung") ||
            packageName.contains("huawei") ||
            packageName.contains("miui") ||
            packageName.contains("xiaomi") ||
            packageName.contains("oppo") ||
            packageName.contains("vivo") ||
            packageName.contains("realme") ||
            packageName.contains("oneplus") ||
            packageName.contains("motorola") ||
            packageName.contains("sony")) {
            
            val nodeInfo = event.source // Récupère le nœud racine de la fenêtre
            val ussdText = extractTextFromNode(nodeInfo) // Extrait tout le texte visible dans la fenêtre
            
            // Liste des mots-clés indiquant que le code est en cours d'exécution (pas de réponse finale)
            val ignoreKeywords = listOf("patientez", "cours d'exécution", "loading", "wait", "ussd code running", "du code")
            
            // Si du texte a été trouvé
            if (ussdText.isNotEmpty()) {
                Log.d(TAG, "Texte USSD détecté: $ussdText") // Log du texte trouvé

                // IMPORTANT: Vérifier d'abord si c'est un message d'attente à ignorer
                // Si le texte contient un mot-clé "ignorer", on ne fait rien pour l'instant
                if (ignoreKeywords.any { ussdText.lowercase().contains(it) }) {
                    Log.d(TAG, "Message de chargement ignoré")
                    return // Quitte la fonction, on attend le prochain événement avec la vraie réponse
                }
                
                // Si ce n'est pas un message ignoré, c'est la réponse finale
                // Détermine si le message indique un succès ou un échec
                val isSuccess = checkSuccess(ussdText)
                
                // Envoie la réponse à l'application Flutter via le MethodChannel
                Handler(Looper.getMainLooper()).post {
                    val responseData = mapOf(
                        "code" to currentCode, // Renvoie le code qui a été exécuté
                        "response" to ussdText, // Renvoie le texte de la réponse USSD
                        "success" to isSuccess // Renvoie si c'est un succès ou non
                    )
                    methodChannel?.invokeMethod("rechargeResponse", responseData) // Appel de la méthode Dart
                }
                
                // Programme la fermeture automatique du dialogue USSD après 2 secondes
                Handler(Looper.getMainLooper()).postDelayed({
                    Log.d(TAG, "Tentative de fermeture du dialogue USSD pour: $currentCode success---> $isSuccess")
                    closeUssdDialog(nodeInfo) // Appelle la fonction pour fermer le dialogue
                }, 1000)

                // On a reçu la réponse, on arrête d'attendre
                isWaitingForResponse = false
            }
        }
    }
    
    // Fonction pour déterminer si la réponse USSD est un succès ou un échec
    private fun checkSuccess(response: String): Boolean {
        // Liste des mots-clés indiquant un succès
        val successKeywords = listOf(
            "effectue", "effectué", "success", "réussi", "reussi",
            "effectue.", "complete", "complété", "valide", "validé",
            "credit", "crédit", "recharged", "ajouté", "accepté",
            "successful", "activated", "activé", "confirmed", "confirmé"
        )
        
        // Liste des mots-clés indiquant un échec
        val failureKeywords = listOf(
            "erreur", "error", "failed", "échec", "echoue", "invalid",
            "invalide", "expired", "expiré", "insufficient", "insufisant"
        )
        
        val lowerResponse = response.lowercase() // Convertit en minuscules pour la comparaison
        
        // Si la réponse contient un mot-clé d'échec, retourne false
        if (failureKeywords.any { lowerResponse.contains(it) }) {
            return false
        }
        
        // Si la réponse contient un mot-clé de succès, retourne true
        return successKeywords.any { lowerResponse.contains(it) }
    }
    
    // Fonction récursive pour extraire tout le texte d'un nœud d'accessibilité et de ses enfants
    private fun extractTextFromNode(nodeInfo: AccessibilityNodeInfo?): String {
        if (nodeInfo == null) return "" // Si le nœud est vide, retourne chaîne vide
        
        val text = StringBuilder() // Utilise StringBuilder pour construire le texte
        
        // Fonction locale récursive pour parcourir l'arbre des vues
        fun traverse(node: AccessibilityNodeInfo?) {
            if (node == null) return
            
            // Si le nœud a du texte, on l'ajoute
            node.text?.let {
                if (it.isNotEmpty()) {
                    text.append(it).append("\n") // Ajoute le texte et un saut de ligne
                }
            }
            
            // Parcourt tous les enfants du nœud actuel
            for (i in 0 until node.childCount) {
                traverse(node.getChild(i))
            }
        }
        
        traverse(nodeInfo) // Lance le parcours depuis la racine
        return text.toString().trim() // Retourne le texte complet nettoyé
    }
    
    // Fonction pour tenter de fermer le dialogue USSD automatiquement
    private fun closeUssdDialog(nodeInfo: AccessibilityNodeInfo?) {
        if (nodeInfo == null) return
        
        // Fonction récursive pour trouver et cliquer sur un bouton de fermeture
        fun findAndClickButton(node: AccessibilityNodeInfo?): Boolean {
            if (node == null) return false
            
            // Si le nœud est cliquable (c'est un bouton potentiel)
            if (node.isClickable) {
                val text = node.text?.toString()?.lowercase() ?: ""
                // Vérifie si le texte du bouton correspond à une action de fermeture/ok
                if (text.contains("ok") || text.contains("fermer") || 
                    text.contains("close") || text.contains("cancel") || 
                    text.contains("dismiss") || text.contains("annuler")) {
                    node.performAction(AccessibilityNodeInfo.ACTION_CLICK) // Simule un clic
                    Log.d(TAG, "Bouton cliqué: $text")
                    return true // Bouton trouvé et cliqué
                }
            }
            
            // Recherche récursive dans les enfants
            for (i in 0 until node.childCount) {
                if (findAndClickButton(node.getChild(i))) {
                    return true
                }
            }
            return false
        }
        
        // Essaie d'abord de trouver et cliquer sur un bouton
        if (!findAndClickButton(nodeInfo)) {
             // Si aucun bouton n'est trouvé, on utilise l'action globale "Retour"
             // C'est une sécurité si le bouton OK n'est pas accessible ou détecté
             performGlobalAction(GLOBAL_ACTION_BACK)
             Log.d(TAG, "Aucun bouton trouvé, action Retour global utilisée")
        }
    }
    
    // Méthode appelée si le service est interrompu par le système
    override fun onInterrupt() {
        instance = null
        isWaitingForResponse = false
        currentCode = ""
        Log.d(TAG, "Service interrompu")
    }
}

