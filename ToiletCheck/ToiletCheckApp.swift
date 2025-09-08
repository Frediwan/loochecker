//
//  ToiletCheckApp.swift
//  ToiletCheck
//
//  Created by Frederik Menke on 10.06.25.
//

import SwiftUI
import CloudKit
import CoreLocation
import UserNotifications

@main
struct ToiletCheckApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some Scene {
        WindowGroup {
            StartView()
                .preferredColorScheme(.light) // Erzwingt Light Mode für die gesamte App
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                CloudKitManager.shared.saveDebugLog("Scene aktiv – Subscriptions aktualisieren")
                CloudKitManager.shared.setupSubscriptions()
            }
        }
    }
}

class AppDelegate: NSObject, UIApplicationDelegate, CLLocationManagerDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        print("[DEBUG] App wird gestartet - Registriere für Push-Benachrichtigungen")
        CloudKitManager.shared.saveDebugLog("App wird gestartet - Registriere für Push-Benachrichtigungen")
        
        // DATUM/ZEIT DEBUG: Überprüfe aktuelle Systemzeit
        CloudKitManager.shared.debugCurrentDateTime()
        
        // ZEITZONE TEST: Teste Zeitzonen-Korrektur
        CloudKitManager.shared.testTimezoneCorrection()
        
        // CLOUDKIT DEBUG TEST: Teste ob Debug-Logs in CloudKit gespeichert werden
        CloudKitManager.shared.testDebugLogCloudKit()
        
        // CLOUDKIT STATUS CHECK: Überprüfe CloudKit-Status und Berechtigungen
        CloudKitManager.shared.checkCloudKitStatus()
        
        // DIRECT CLOUDKIT TEST: Teste direkten CloudKit-Write
        CloudKitManager.shared.testDirectCloudKitWrite()
        
        // TIMESTAMP TEST: Erstelle Test-Debug-Log mit aktuellem Datum
        CloudKitManager.shared.createTestDebugLogWithCurrentDate()
        
        // DEBUG-LOG LOADING TEST: Teste das Laden der Debug-Logs
        CloudKitManager.shared.testDebugLogLoading()
        
        // ENVIRONMENT INFO: Logge Umgebungs-Info für Production-Debugging
        CloudKitManager.shared.logEnvironmentInfo()
        
        // JOIN TEST: Teste Join-Prozess mit einem echten Code (nur für Debugging)
        CloudKitManager.shared.testRealJoinProcess()
        
        // DEBUG TEST: Teste alle Debug-Funktionen manuell
        CloudKitManager.shared.testAllDebugFunctions()
        
        // SIMPLE DEBUG TEST: Einfacher Test für Build 28+
        CloudKitManager.shared.simpleDebugTest()
        
        // MINIMAL DEBUG TEST: Nur ein Log für Build 29+
        CloudKitManager.shared.minimalDebugTest()
        
        // DIRECT CLOUDKIT WRITE TEST: Direkter Write ohne saveDebugLog Wrapper
        CloudKitManager.shared.directCloudKitWriteTest()
        
        // CLEANUP TEST: Teste Debug-Log-Löschung (nur für Development)
        // CloudKitManager.shared.clearOldDebugLogs(olderThanDays: 1) { success in
        //     print("🧹 Debug-Log-Cleanup: \(success ? "Erfolgreich" : "Fehlgeschlagen")")
        // }
        
        // Diagnose: Notification Settings
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                print("[DEBUG] Notification authorization status: \(settings.authorizationStatus.rawValue)")
                print("[DEBUG] Push registered: \(UIApplication.shared.isRegisteredForRemoteNotifications)")
            }
        }

        // Konfiguriere Standortberechtigung
        setupLocationPermissions()
        
        // Push-Benachrichtigungen registrieren
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if granted {
                print("[DEBUG] Push-Benachrichtigungen wurden vom User erlaubt")
                CloudKitManager.shared.saveDebugLog("Push-Benachrichtigungen wurden vom User erlaubt")
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            } else {
                print("[ERROR] Push-Benachrichtigungen wurden vom User nicht erlaubt")
                CloudKitManager.shared.saveDebugLog("Push-Benachrichtigungen wurden vom User nicht erlaubt", type: "error")
                if let error = error {
                    print("[ERROR] Push-Berechtigung Fehler: \(error.localizedDescription)")
                    CloudKitManager.shared.saveDebugLog("Push-Berechtigung Fehler: \(error.localizedDescription)", type: "error")
                }
            }
        }
        
        // Prüfe, ob die App durch eine Push-Benachrichtigung gestartet wurde
        if let remoteNotification = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            print("[DEBUG] App wurde durch Push-Benachrichtigung gestartet")
            CloudKitManager.shared.saveDebugLog("App wurde durch Push-Benachrichtigung gestartet")
            handlePushNotification(remoteNotification)
        }
        
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Versuche bei jedem Aktivieren erneut, einen APNs-Token zu registrieren (hilft bei TestFlight-Diagnose)
        DispatchQueue.main.async {
            print("[DEBUG] AppDidBecomeActive – versuche APNs-Registrierung")
            CloudKitManager.shared.saveDebugLog("AppDidBecomeActive – versuche APNs-Registrierung")
            UIApplication.shared.registerForRemoteNotifications()
        }
    }
    
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable : Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        print("[DEBUG] Remote Notification empfangen: \(userInfo)")
        CloudKitManager.shared.saveDebugLog("Remote Notification empfangen: \(userInfo)")
        
        handlePushNotification(userInfo)
        completionHandler(.newData)
    }
    
    private func handlePushNotification(_ userInfo: [AnyHashable: Any]) {
        // Prüfe ob es eine CloudKit Notification ist
        if let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) {
            print("[DEBUG] CloudKit Push-Benachrichtigung empfangen - SubscriptionID: \(notification.subscriptionID ?? "unbekannt")")
            CloudKitManager.shared.saveDebugLog("CloudKit Push-Benachrichtigung empfangen - SubscriptionID: \(notification.subscriptionID ?? "unbekannt")")
            
            if let databaseNotification = notification as? CKDatabaseNotification {
                // Leite die Notification an den CloudKitManager weiter
                CloudKitManager.shared.handleDatabaseNotification(databaseNotification)
                // Nach Eingang sofort Daten aktualisieren (own + joined)
                CloudKitManager.shared.fetchLocations { locations in
                    AppData.shared.prefetchedLocations = locations
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    }
                }
            } else if let queryNotification = notification as? CKQueryNotification {
                print("[DEBUG] Query Notification empfangen - RecordID: \(queryNotification.recordID?.recordName ?? "unbekannt")")
                CloudKitManager.shared.saveDebugLog("Query Notification empfangen - RecordID: \(queryNotification.recordID?.recordName ?? "unbekannt")")
                // Leite die Query-Notification an den CloudKitManager weiter
                CloudKitManager.shared.handleQueryNotification(queryNotification)
                // Bei konkreten Record-Änderungen ebenfalls Reload auslösen
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                }
            }
        } else {
            print("[DEBUG] Keine CloudKit Notification erkannt in: \(userInfo)")
            CloudKitManager.shared.saveDebugLog("Keine CloudKit Notification erkannt in: \(userInfo)")
        }
    }
    
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenParts = deviceToken.map { String(format: "%02.2hhx", $0) }
        let token = tokenParts.joined()
        print("[DEBUG] Push-Token erfolgreich registriert: \(token)")
        CloudKitManager.shared.saveDebugLog("Push-Token erfolgreich registriert: \(token)")
    }
    
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("[ERROR] Fehler bei der Push-Token Registrierung: \(error.localizedDescription)")
        CloudKitManager.shared.saveDebugLog("Fehler bei der Push-Token Registrierung: \(error.localizedDescription)", type: "error")
    }
    
    // MARK: - CloudKit Sharing Annahme
    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        print("[DEBUG] Nutzer akzeptiert CloudKit Share: \(cloudKitShareMetadata.containerIdentifier)")
        CloudKitManager.shared.saveDebugLog("Nutzer akzeptiert CloudKit Share: \(cloudKitShareMetadata.containerIdentifier)")
        
        let op = CKAcceptSharesOperation(shareMetadatas: [cloudKitShareMetadata])
        op.perShareResultBlock = { metadata, result in
            switch result {
            case .success:
                print("[DEBUG] Share akzeptiert: \(metadata.share.recordID.recordName)")
                CloudKitManager.shared.saveDebugLog("Share akzeptiert: \(metadata.share.recordID.recordName)")
            case .failure(let error):
                print("[ERROR] Share-Annahme fehlgeschlagen: \(error.localizedDescription)")
                CloudKitManager.shared.saveDebugLog("Share-Annahme fehlgeschlagen: \(error.localizedDescription)", type: "error")
            }
        }
        op.acceptSharesResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Alle Shares akzeptiert – erstelle Subscriptions für beigetretene Locations")
                CloudKitManager.shared.saveDebugLog("Alle Shares akzeptiert – erstelle Subscriptions für beigetretene Locations")
                
                // Für jeden akzeptierten Share eine Subscription erstellen
                for metadata in [cloudKitShareMetadata] {
                    let locationRecordID = metadata.share.recordID
                    CloudKitManager.shared.didAcceptShare(for: locationRecordID)
                }
                
                // Lade Daten neu
                CloudKitManager.shared.fetchLocations { _ in
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    }
                }
            case .failure(let error):
                print("[ERROR] AcceptSharesOperation fehlgeschlagen: \(error.localizedDescription)")
                CloudKitManager.shared.saveDebugLog("AcceptSharesOperation fehlgeschlagen: \(error.localizedDescription)", type: "error")
            }
        }
        CKContainer.default().add(op)
    }
    
    // MARK: - Location Permissions
    private func setupLocationPermissions() {
        // Die Standortberechtigung wird automatisch angefordert, wenn CLLocationManager verwendet wird
        // Die Berechtigungstexte müssen in der Target-Konfiguration in Xcode hinzugefügt werden:
        // 1. Öffne das Xcode-Projekt
        // 2. Wähle das Target "ToiletCheck"
        // 3. Gehe zu "Info" Tab
        // 4. Füge diese Keys hinzu:
        //    - NSLocationWhenInUseUsageDescription
        //    - NSLocationAlwaysAndWhenInUseUsageDescription
        // 5. Setze die Werte auf: "Diese App benötigt Zugriff auf Ihren Standort, um öffentliche Toiletten in Ihrer Nähe anzuzeigen und Entfernungen zu berechnen."
        
        print("[DEBUG] Standortberechtigung konfiguriert")
        CloudKitManager.shared.saveDebugLog("Standortberechtigung konfiguriert")
    }

    // MARK: - UNUserNotificationCenterDelegate
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Zeige Banner/Sound auch im Vordergrund
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        // Beim Tippen auf die Benachrichtigung Daten nachladen
        let userInfo = response.notification.request.content.userInfo
        handlePushNotification(userInfo)
        completionHandler()
    }
}
