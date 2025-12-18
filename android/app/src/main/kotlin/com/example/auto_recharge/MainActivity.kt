package com.example.auto_recharge

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.util.Log
import android.telecom.TelecomManager
import android.telecom.PhoneAccountHandle
import android.telecom.PhoneAccount
import android.content.ComponentName

// Activité principale de l'application, point d'entrée Android
class MainActivity: FlutterActivity() {
      // Nom du canal de communication entre Flutter et Android
    private val CHANNEL = "recharge_channel"
    
    // Configuration du moteur Flutter lors du démarrage
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
            // Création du canal de communication pour échanger des messages
        val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        RechargeAccessibilityService.methodChannel = methodChannel // Partage le canal avec le service d'accessibilité
        
            // Gestion des appels de méthode venant de Flutter
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
               // Demande d'exécution d'un code USSD
              "executeRecharge" -> {
                    val code = call.argument<String>("code") ?: "" // Récupère le code
                    val ussdFormat = call.argument<String>("format") ?: "*888*CODE#" // Récupère le format
                    val simSlot = call.argument<Int>("simSlot") ?: -1 // Récupère le slot SIM
                    executeRechargeCode(code, ussdFormat, simSlot) // Lance l'exécution
                    result.success(true) // Retourne un succès immédiat à Flutter (l'appel est lancé)
                }
                // Vérifie si le service d'accessibilité est activé dans les paramètres Android
                "checkAccessibility" -> {
                    result.success(isAccessibilityServiceEnabled())
                }
                 // Ouvre la page des paramètres d'accessibilité pour l'utilisateur
                "openAccessibilitySettings" -> {
                    openAccessibilitySettings()
                    result.success(true)
                }
                else -> result.notImplemented() // Méthode inconnue
            }
        }
    }

     // Fonction pour exécuter un code USSD avec gestion SIM et erreurs
    private fun executeRechargeCode(code: String, format: String, simSlot: Int = -1) {
        // Remplace le mot-clé CODE par le vrai code dans le format
        val ussdCode = format.replace("CODE", code)
        
        // Sauvegarde le code en cours pour que le service d'accessibilité sache quoi surveiller
        RechargeAccessibilityService.currentCode = code
        RechargeAccessibilityService.isWaitingForResponse = true // Active l'écoute des réponses
        
        Log.d("MainActivity", "Exécution du code: $ussdCode sur SIM slot: $simSlot")
        
        try {
            // Encode le caractère # pour l'URI (nécessaire pour USSD)
            val encodedCode = ussdCode.replace("#", Uri.encode("#"))
            // Prépare l'intention d'appel
            val intent = Intent(Intent.ACTION_CALL).apply {
                data = Uri.parse("tel:$encodedCode")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK // Nécessaire car lancé hors d'une activité visible parfois
            }
            
            // Gestion de la sélection de la carte SIM
            if (simSlot >= 0) {
                val telecomManager = getSystemService(TELECOM_SERVICE) as TelecomManager
                val phoneAccounts = telecomManager.callCapablePhoneAccounts
                
                // Sélection par index de slot si disponible
                if (phoneAccounts.size > simSlot) {
                    intent.putExtra(
                        "android.telecom.extra.PHONE_ACCOUNT_HANDLE", 
                        phoneAccounts[simSlot]
                    )
                } else {
                    Log.w("MainActivity", "Slot $simSlot non disponible, utilisation défaut")
                }
            }
            
            startActivity(intent) // Lance l'appel USSD
            
            // Démarre un timer de sécurité côté Android (watchdog)
            // Si le service d'accessibilité ne répond pas après 25s, on envoie un timeout
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (RechargeAccessibilityService.isWaitingForResponse && 
                    RechargeAccessibilityService.currentCode == code) {
                    Log.d("MainActivity", "Timeout Android pour le code: $code")
                    
                    val responseData = mapOf(
                        "code" to code,
                        "response" to "Timeout: Service d'accessibilité non détecté",
                        "success" to false
                    )
                    RechargeAccessibilityService.methodChannel?.invokeMethod("rechargeResponse", responseData)
                    RechargeAccessibilityService.isWaitingForResponse = false
                    RechargeAccessibilityService.currentCode = ""
                }
            }, 25000) // 25 secondes de délai
            
        } catch (e: Exception) {
            Log.e("MainActivity", "Erreur lors de l'exécution USSD: ${e.message}")
            // En cas d'exception (ex: permission manquante), on informe Flutter
            val responseData = mapOf(
                "code" to code,
                "response" to "Erreur: ${e.message}",
                "success" to false
            )
            RechargeAccessibilityService.methodChannel?.invokeMethod("rechargeResponse", responseData)
            RechargeAccessibilityService.isWaitingForResponse = false
            RechargeAccessibilityService.currentCode = ""
        }
    }

        // Vérifie si le service d'accessibilité de cette application est activé
    private fun isAccessibilityServiceEnabled(): Boolean {
        val service = "$packageName/${RechargeAccessibilityService::class.java.canonicalName}"
        val enabledServices = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        )
        return enabledServices?.contains(service) == true
    }

        // Ouvre l'écran des paramètres d'accessibilité
    private fun openAccessibilitySettings() {
        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
        startActivity(intent)
    }
}
