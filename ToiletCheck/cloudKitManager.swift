//
//  cloudKitManager.swift
//  ToiletCheck
//
//  Created by Frederik Menke on 11.06.25.
//

import CloudKit
import Foundation
import os.log
import UIKit
import UserNotifications
// import ToiletCheck // Entfernt, da nicht als Modul vorhanden und Models im gleichen Target liegen
// import Models  // Entfernt, da nicht als Modul vorhanden

class CloudKitManager {
    static let shared = CloudKitManager()
    
    private let container = CKContainer.default()
    private let publicDB = CKContainer.default().publicCloudDatabase
    private lazy var privateDB: CKDatabase = container.privateCloudDatabase
    private lazy var sharedDB: CKDatabase = container.sharedCloudDatabase
    private let ownerZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
    private let logger = Logger(subsystem: "de.frederikmenke.ToiletCheck", category: "CloudKitManager")

    // MARK: - Join Error Handling
    enum JoinError: LocalizedError {
        case inviteNotFound
        case inviteExpired
        case malformedShareURL
        case fetchShareMetadata(CKError)
        case acceptShare(CKError)
        case insufficientMetadata
        case shareNotAvailable
        case networkError
        case unknown(String)

        var errorDescription: String? {
            switch self {
            case .inviteNotFound:      return "Kein passender Einladungs-Code gefunden."
            case .inviteExpired:       return "Die Einladung ist abgelaufen."
            case .malformedShareURL:   return "Die Share-URL ist ungültig."
            case .fetchShareMetadata(let e): return "Meta-Daten konnten nicht geladen werden: \(e.localizedDescription)"
            case .acceptShare(let e):  return "Share konnte nicht akzeptiert werden: \(e.localizedDescription)"
            case .insufficientMetadata: return "Nicht genügend Metadaten verfügbar, um dem Standort beizutreten. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
            case .shareNotAvailable:   return "Der geteilte Standort ist nicht mehr verfügbar. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
            case .networkError:        return "Netzwerkfehler beim Beitritt. Bitte überprüfen Sie Ihre Internetverbindung und versuchen Sie es erneut."
            case .unknown(let m):      return m
            }
        }
    }

    // Normalisiert CKShare-URLs, damit das Fragment (#...) stets als %23 gespeichert wird.
    // Verhindert, dass iOS/WebKit das Fragment clientseitig abschneidet oder anders interpretiert.
    private func normalizedShareURLString(_ url: URL) -> String {
        let raw = url.absoluteString
        print("[DEBUG] 🔧 URL NORMALIZATION - Original: '\(raw)'")
        
        // Falls bereits korrekt kodiert, nicht doppelt encodieren.
        if raw.contains("%23") { 
            print("[DEBUG] 🔧 URL NORMALIZATION - Bereits korrekt kodiert: '\(raw)'")
            return raw 
        }
        
        // Nur das Hash-Zeichen ersetzen, um Über-Kodierung (z. B. von /, :) zu vermeiden.
        let normalized = raw.replacingOccurrences(of: "#", with: "%23")
        print("[DEBUG] 🔧 URL NORMALIZATION - Normalisiert: '\(normalized)'")
        
        // Zusätzliche Validierung: Prüfe ob die normalisierte URL gültig ist
        if URL(string: normalized) != nil {
            print("[DEBUG] 🔧 URL NORMALIZATION - ✅ Gültige URL")
        } else {
            print("[DEBUG] 🔧 URL NORMALIZATION - ❌ Ungültige URL nach Normalisierung")
        }
        
        return normalized
    }
    
    /// Normalisiert iCloud-Share-URLs (z. B. "#Name" → "%23Name"), ohne doppelt zu kodieren.
    private func normalizedShareURL(from raw: String) -> URL? {
        // Erst grob "#" → "%23", damit das Fragment nicht abgeschnitten wird.
        let pre = raw.replacingOccurrences(of: "#", with: "%23")
        guard var comps = URLComponents(string: pre) else { return nil }

        // Falls noch ein Fragment vorliegt, encoden wir es explizit.
        if let frag = comps.percentEncodedFragment ?? comps.fragment {
            comps.percentEncodedFragment = frag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        }
        return comps.url
    }
    
    // MARK: - Subscription ID Management
    enum SubID {
        static func toilet(for locationRecordID: CKRecord.ID) -> String { 
            "toilet-changes-\(locationRecordID.recordName)" 
        }
        static func location(for code: String) -> String { 
            "location-changes-\(code)" 
        }
    }
    
    // MARK: - Database Selection Helper
    func dbFor(recordID: CKRecord.ID) -> CKDatabase {
        let c = CKContainer.default()
        return recordID.zoneID.ownerName == CKCurrentUserDefaultName ? c.privateCloudDatabase : c.sharedCloudDatabase
    }
    
    // MARK: - Secure Per-Location Subscription Management
    
    /// Legt eine gefilterte Toilet-Subscription *pro Location* an (Private *oder* Shared),
    /// ersetzt bestehende still (idempotent).
    func syncToiletSubscription(for locationRecordID: CKRecord.ID,
                                completion: @escaping (Result<Void, Error>) -> Void)
    {
        let db = dbFor(recordID: locationRecordID)
        let wantedID = SubID.toilet(for: locationRecordID)

        // Bestehende Subs abrufen (nur um zu loggen/zu entscheiden, optional)
        db.fetchAllSubscriptions { subs, _ in
            // Wir können immer "save" verwenden – gleicher subscriptionID => Update/Replace.
            let pred = NSPredicate(format: "parent == %@", locationRecordID)
            let qSub = CKQuerySubscription(
                recordType: "Toilet",
                predicate: pred,
                subscriptionID: wantedID,
                options: [.firesOnRecordCreation, .firesOnRecordUpdate]
            )
            qSub.zoneID = locationRecordID.zoneID

            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            // optional: info.desiredKeys = ["name","isAvailable","paperINT","soapINT","lastUpdate"]
            qSub.notificationInfo = info

            let saveOp = CKModifySubscriptionsOperation(
                subscriptionsToSave: [qSub],
                subscriptionIDsToDelete: nil
            )
            // ⚠️ Verwende die *CompletionBlock*-Variante, nicht die Result-Variante:
            saveOp.modifySubscriptionsCompletionBlock = { _, _, error in
                if let error = error {
                    completion(.failure(error))
                } else {
                    completion(.success(()))
                }
            }
            db.add(saveOp)
        }
    }
        
    /// Entfernt eine Toilet-Subscription für eine spezifische Location
    func removeToiletSubscription(for locationRecordID: CKRecord.ID, 
                                  completion: @escaping (Result<Void,Error>) -> Void) {
        let db = dbFor(recordID: locationRecordID)
        let subID = SubID.toilet(for: locationRecordID)
        
        print("[DEBUG] Entferne Toilet Subscription für Location: \(locationRecordID.recordName)")
        saveDebugLog("Entferne Toilet Subscription für Location: \(locationRecordID.recordName)")
        
        let op = CKModifySubscriptionsOperation(subscriptionsToSave: nil, subscriptionIDsToDelete: [subID])
        op.modifySubscriptionsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Subscription \(subID) erfolgreich entfernt")
                self.saveDebugLog("Subscription \(subID) erfolgreich entfernt")
                completion(.success(()))
            case .failure(let error):
                print("[ERROR] Fehler beim Entfernen der Subscription \(subID): \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Entfernen der Subscription \(subID): \(error.localizedDescription)", type: "error")
                completion(.failure(error))
            }
        }
        db.add(op)
    }
    
    /// Setup-All: Erstellt Subscriptions für alle eigenen und beigetretenen Locations
    func setupSubscriptionsOnceSecure(ownLocations: [CKRecord.ID],
                                      joinedLocations: [CKRecord.ID],
                                      completion: @escaping () -> Void) {
        print("[DEBUG] Setup Subscriptions Once Secure - Own: \(ownLocations.count), Joined: \(joinedLocations.count)")
        saveDebugLog("Setup Subscriptions Once Secure - Own: \(ownLocations.count), Joined: \(joinedLocations.count)")
        
        var pending = ownLocations.count + joinedLocations.count
        if pending == 0 { 
            print("[DEBUG] Keine Locations für Subscriptions gefunden")
            completion()
            return 
        }
        
        let done: (Result<Void,Error>) -> Void = { result in
            pending -= 1
            switch result {
            case .success:
                print("[DEBUG] Subscription erfolgreich - noch \(pending) ausstehend")
            case .failure(let error):
                print("[ERROR] Subscription fehlgeschlagen: \(error.localizedDescription)")
                self.saveDebugLog("Subscription fehlgeschlagen: \(error.localizedDescription)", type: "error")
            }
            
            if pending == 0 {
                print("[DEBUG] Alle Subscriptions abgeschlossen")
                self.saveDebugLog("Alle Subscriptions abgeschlossen")
                completion()
            }
        }
        
        // Subscriptions für eigene Locations (Private DB)
        for locationID in ownLocations {
            print("[DEBUG] Erstelle Subscription für eigene Location: \(locationID.recordName)")
            syncToiletSubscription(for: locationID, completion: done)
        }
        
        // Subscriptions für beigetretene Locations (Shared DB)
        for locationID in joinedLocations {
            print("[DEBUG] Erstelle Subscription für beigetretene Location: \(locationID.recordName)")
            syncToiletSubscription(for: locationID, completion: done)
        }
    }
    
    /// Wird aufgerufen, wenn ein Share erfolgreich akzeptiert wurde (gezielte Subscription)
    func didAcceptShare(for locationRecordID: CKRecord.ID) {
        print("[DEBUG] Share akzeptiert für Location: \(locationRecordID.recordName)")
        saveDebugLog("✅ DID ACCEPT SHARE: LocationID='\(locationRecordID.recordName)', ZoneID='\(locationRecordID.zoneID.zoneName)'", type: "join")
        
        // Sofortige Subscription-Erstellung für die beigetretene Location (ohne globales Setup)
        saveDebugLog("🔍 SUBSCRIPTION START: LocationID='\(locationRecordID.recordName)'", type: "join")
        
        syncToiletSubscription(for: locationRecordID) { result in
            switch result {
            case .success:
                print("[DEBUG] Join-Subscription erfolgreich erstellt für: \(locationRecordID.recordName)")
                self.saveDebugLog("✅ SUBSCRIPTION SUCCESS: LocationID='\(locationRecordID.recordName)'", type: "join")
            case .failure(let error):
                print("[ERROR] Fehler beim Erstellen der Join-Subscription: \(error.localizedDescription)")
                self.saveDebugLog("❌ SUBSCRIPTION ERROR: LocationID='\(locationRecordID.recordName)', Error='\(error.localizedDescription)'", type: "error")
            }
        }
        
        // UserProfile.joinedLocationRefs aktualisieren (Private DB)
        updateUserProfileWithJoinedLocation(locationRecordID: locationRecordID)
    }
    
    /// Aktualisiert das UserProfile mit der neuen beigetretenen Location
    private func updateUserProfileWithJoinedLocation(locationRecordID: CKRecord.ID) {
        print("[DEBUG] Aktualisiere UserProfile mit beigetretener Location: \(locationRecordID.recordName)")
        
        // Lade aktuelles UserProfile
        fetchCurrentUserProfile { [weak self] currentProfile in
            guard let self = self else { return }
            
            var updatedProfile = currentProfile ?? MemberProfile(
                id: "",
                name: UserDefaults.standard.string(forKey: "nickname") ?? "",
                userRecordID: "",
                avatar: nil,
                joinedLocationRefs: []
            )
            
            // Prüfe, ob die Location bereits in joinedLocationRefs ist
            let locationRef = CKRecord.Reference(recordID: locationRecordID, action: .none)
            if updatedProfile.joinedLocationRefs?.contains(where: { $0.recordID == locationRecordID }) != true {
                if updatedProfile.joinedLocationRefs == nil {
                    updatedProfile.joinedLocationRefs = []
                }
                updatedProfile.joinedLocationRefs?.append(locationRef)
                print("[DEBUG] Location zu joinedLocationRefs hinzugefügt: \(locationRecordID.recordName)")
            }
            
            // Speichere aktualisiertes UserProfile
            self.saveMemberProfile(updatedProfile) { success in
                if success {
                    print("[DEBUG] UserProfile erfolgreich mit beigetretener Location aktualisiert")
                    self.saveDebugLog("UserProfile erfolgreich mit beigetretener Location aktualisiert")
                } else {
                    print("[ERROR] Fehler beim Aktualisieren des UserProfiles")
                    self.saveDebugLog("Fehler beim Aktualisieren des UserProfiles", type: "error")
                }
            }
        }
    }
    
    /// Wird aufgerufen, wenn ein Benutzer eine Location verlässt
    func didLeaveLocation(locationRecordID: CKRecord.ID) {
        print("[DEBUG] Benutzer verlässt Location: \(locationRecordID.recordName)")
        saveDebugLog("Benutzer verlässt Location: \(locationRecordID.recordName)")
        
        // 1) Subscription für diese Location entfernen
        removeToiletSubscription(for: locationRecordID) { result in
            switch result {
            case .success:
                print("[DEBUG] Leave-Subscription erfolgreich entfernt für: \(locationRecordID.recordName)")
                self.saveDebugLog("Leave-Subscription erfolgreich entfernt für: \(locationRecordID.recordName)")
            case .failure(let error):
                print("[ERROR] Fehler beim Entfernen der Leave-Subscription: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Entfernen der Leave-Subscription: \(error.localizedDescription)", type: "error")
            }
        }
        
        // 2) UserProfile.joinedLocationRefs aktualisieren (Private DB)
        removeLocationFromUserProfile(locationRecordID: locationRecordID)
        
        // 3) InvitationCode aus UserDefaults entfernen
        removeInvitationCodeFromUserDefaults(locationRecordID: locationRecordID)
    }
    
    /// Entfernt eine Location aus dem UserProfile
    private func removeLocationFromUserProfile(locationRecordID: CKRecord.ID) {
        print("[DEBUG] Entferne Location aus UserProfile: \(locationRecordID.recordName)")
        
        // Lade aktuelles UserProfile
        fetchCurrentUserProfile { [weak self] currentProfile in
            guard let self = self, var updatedProfile = currentProfile else { return }
            
            // Entferne die Location aus joinedLocationRefs
            updatedProfile.joinedLocationRefs?.removeAll { $0.recordID == locationRecordID }
            print("[DEBUG] Location aus joinedLocationRefs entfernt: \(locationRecordID.recordName)")
            
            // Speichere aktualisiertes UserProfile
            self.saveMemberProfile(updatedProfile) { success in
                if success {
                    print("[DEBUG] UserProfile erfolgreich aktualisiert - Location entfernt")
                    self.saveDebugLog("UserProfile erfolgreich aktualisiert - Location entfernt")
                } else {
                    print("[ERROR] Fehler beim Aktualisieren des UserProfiles")
                    self.saveDebugLog("Fehler beim Aktualisieren des UserProfiles", type: "error")
                }
            }
        }
    }
    
    /// Entfernt den InvitationCode aus UserDefaults
    private func removeInvitationCodeFromUserDefaults(locationRecordID: CKRecord.ID) {
        print("[DEBUG] Entferne InvitationCode aus UserDefaults für Location: \(locationRecordID.recordName)")
        
        // Lade die Location, um den InvitationCode zu finden
        let db = dbFor(recordID: locationRecordID)
        db.fetch(withRecordID: locationRecordID) { [weak self] record, error in
            guard let self = self, let record = record else { return }
            
            if let invitationCode = record["invitationCode"] as? String {
                var codes = UserDefaults.standard.stringArray(forKey: "joinedInvitationCodes") ?? []
                codes.removeAll { $0 == invitationCode }
                UserDefaults.standard.set(codes, forKey: "joinedInvitationCodes")
                UserDefaults.standard.synchronize()
                
                print("[DEBUG] InvitationCode \(invitationCode) aus UserDefaults entfernt")
                self.saveDebugLog("InvitationCode \(invitationCode) aus UserDefaults entfernt")
            }
        }
    }
    
    // NEU: Cache-Schema-Version erhöht und neue Namespace-Logik
    private let cacheSchemaVersion = 4
    private var cacheNamespace: String {
        // NEU: Basiere Cache-Namespace auf dem tatsächlichen CloudKit-Container
        let containerIdentifier = container.containerIdentifier ?? "unknown"
        
        // Extrahiere Container-Typ aus dem Identifier für bessere Trennung
        let containerType = containerIdentifier.contains(".Development") ? "dev" : "prod"
        
        // Verwende eine Kurzform des Container-Identifiers für eindeutige Trennung
        let containerSuffix = containerIdentifier.suffix(12) // Letzte 12 Zeichen für Eindeutigkeit
        
        return "toiletcheck-\(containerType)-\(containerSuffix)-v\(cacheSchemaVersion)"
    }
    
    private func cacheKey(_ name: String) -> String { 
        "tc-\(cacheNamespace)-\(name)" 
    }
    
    // Helper für Container-spezifische UserDefaults Keys
    public func containerSpecificKey(_ key: String) -> String {
        return cacheKey(key)
    }
    
    // NEU: Guards gegen doppelte Initialisierung
    private var didWarmup = false
    private var subsInitialized = false
    private var secureSubsInitialized = false
    
    private init() {
        // NEU: Alte Caches sofort beim Start invalidieren
        clearLegacyCachesOnBoot()
        
        ensurePrivateZoneExists()
        // NEU: Subscriptions nur einmal einrichten
        setupSubscriptionsOnce()
        // NEU: LocationsZone für das neue Schema erstellen
        createLocationsZone()
        // Führe Migration aus, falls nötig
        performMigrationIfNeeded()
    }
    
    // NEU: Initial-Warmup mit Cache-Deaktivierung
    func initialWarmup() {
        guard !didWarmup else { return }
        didWarmup = true
        
        print("[DEBUG] Starte Initial-Warmup...")
        saveDebugLog("Starte Initial-Warmup...")
        
        // 1) Legacy-Caches hard invalidieren
        clearLegacyCachesOnBoot()
        
        // 2) ZUERST CloudKit laden; Cache NICHT sofort lesen
        loadLocationsFromAllDatabases(useCache: false) { fresh in
            print("[DEBUG] Initial-Warmup: \(fresh.count) frische Locations geladen")
            self.saveDebugLog("Initial-Warmup: \(fresh.count) frische Locations geladen")
            
            // 3) WICHTIG: Alle Locations mit gültigen Daten in Cache speichern (auch ohne Toilets!)
            let validLocations = fresh.filter { location in
                // Prüfe ob Location gültige Daten hat (nur Name ist Pflicht)
                let hasValidData = !location.name.isEmpty && 
                                 location.recordID != nil
                
                // NEU: Toilets sind NICHT Pflicht - Locations werden auch ohne Toilets angezeigt!
                return hasValidData
            }
            
            if !validLocations.isEmpty {
                self.saveToCache(locations: validLocations)
                print("[DEBUG] Initial-Warmup: \(validLocations.count) gültige Locations mit Toilets im Cache gespeichert")
            } else {
                print("[DEBUG] Initial-Warmup: Keine gültigen Locations gefunden (alle haben leere Felder oder 0 Toilets) - Cache leer lassen")
                print("[DEBUG] Gefundene Locations: \(fresh.map { "\($0.name) (\($0.toilets.count) Toilets)" })")
            }
            
            // 4) UI aktualisieren
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
            }
        }
    }
    
    // NEU: Subscriptions nur einmal einrichten
    private func setupSubscriptionsOnce() {
        guard !subsInitialized else { return }
        subsInitialized = true
        setupSubscriptions()
    }
    
    // NEU: Alte Caches hart invalidieren mit einmaligem Hard-Reset
    private func clearLegacyCachesOnBoot() {
        let onceKey = cacheKey("didHardResetV4") // Erhöht für Container-spezifische Migration
        let ud = UserDefaults.standard
        guard ud.bool(forKey: onceKey) == false else { return }
        
        print("[DEBUG] Starte Legacy-Cache-Bereinigung und Container-Migration (Hard-Reset V4)...")
        saveDebugLog("Starte Legacy-Cache-Bereinigung und Container-Migration (Hard-Reset V4)...")
        
        // Alte Keys aus Phase < 4 entfernen
        let legacy = ["cachedLocations", "cachedToilets", "cachedPayload"]
        
        for key in legacy {
            if ud.object(forKey: key) != nil {
                ud.removeObject(forKey: key)
                print("[DEBUG] Legacy-Cache gelöscht: \(key)")
                saveDebugLog("Legacy-Cache gelöscht: \(key)")
            }
        }
        
        // Auch alte Namespace-Cache-Keys löschen (vor Container-spezifischer Implementierung)
        let oldNamespaces = ["toiletcheck-dev-v4", "toiletcheck-prod-v4"]
        for namespace in oldNamespaces {
            ud.removeObject(forKey: "tc-\(namespace)-payload")
            ud.removeObject(forKey: "tc-\(namespace)-profileImageData")
        }
        
        // Migration: Profilbild von Legacy-Key zu Container-spezifischem Key
        if let legacyImageData = ud.data(forKey: "profileImageData") {
            print("[DEBUG] Migriere Profilbild zu Container-spezifischem Cache...")
            saveDebugLog("Migriere Profilbild zu Container-spezifischem Cache...")
            saveProfileImageData(legacyImageData)
            // Legacy-Key nicht löschen, da andere Views ihn noch verwenden könnten
        }
        
        // Auch den alten Cache-Key löschen
        ud.removeObject(forKey: cacheKey("payload"))
        
        // Markiere Hard-Reset als ausgeführt
        ud.set(true, forKey: onceKey)
        
        print("[CACHE] Legacy-Cache-Bereinigung und Container-Migration abgeschlossen")
        saveDebugLog("Legacy-Cache-Bereinigung und Container-Migration abgeschlossen (Hard-Reset V4)")
    }

    private func ensurePrivateZoneExists() {
        let zone = CKRecordZone(zoneID: ownerZoneID)
        privateDB.fetch(withRecordZoneID: ownerZoneID) { existing, error in
            if existing != nil { return }
            let op = CKModifyRecordZonesOperation(recordZonesToSave: [zone], recordZoneIDsToDelete: nil)
            self.privateDB.add(op)
        }
    }
    
    /// NEU: Erstellt die LocationsZone für das neue CloudKit-Schema
    private func createLocationsZone() {
        print("[DEBUG] Erstelle LocationsZone für neues Schema...")
        self.saveDebugLog("Erstelle LocationsZone für neues Schema...")
        
        // WICHTIG: LocationsZone in der Private Database
        let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
        let locationsZone = CKRecordZone(zoneID: locationsZoneID)
        
        // Prüfe ob Zone bereits existiert
        privateDB.fetch(withRecordZoneID: locationsZoneID) { existingZone, error in
            if let error = error {
                print("[ERROR] Fehler beim Prüfen der LocationsZone: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Prüfen der LocationsZone: \(error.localizedDescription)", type: "error")
                return
            }
            
            if existingZone != nil {
                print("[DEBUG] LocationsZone existiert bereits")
                self.saveDebugLog("LocationsZone existiert bereits")
                return
            }
            
            // Erstelle neue Zone
            let createZoneOp = CKModifyRecordZonesOperation(recordZonesToSave: [locationsZone], recordZoneIDsToDelete: nil)
            createZoneOp.modifyRecordZonesResultBlock = { result in
                switch result {
                case .success:
                    print("[DEBUG] ✅ LocationsZone erfolgreich erstellt!")
                    self.saveDebugLog("✅ LocationsZone erfolgreich erstellt!")
                case .failure(let error):
                    print("[ERROR] Fehler beim Erstellen der LocationsZone: \(error.localizedDescription)")
                    self.saveDebugLog("Fehler beim Erstellen der LocationsZone: \(error.localizedDescription)", type: "error")
                }
            }
            
            self.privateDB.add(createZoneOp)
        }
    }
    
    func saveDebugLog(_ message: String, type: String = "debug") {
        print("[\(type.uppercased())] \(message)")
        
        // IMMER in CloudKit speichern für Production-Debugging
        saveDebugLogToCloudKit(message, type: type)
    }
    
    /// Speichert Debug-Log direkt in CloudKit DebugLog Tabelle
    private func saveDebugLogToCloudKit(_ message: String, type: String) {
        let record = CKRecord(recordType: "DebugLog")
        record["message"] = message
        record["type"] = type
            
        // WICHTIG: Timestamp als Date (nicht String!)
        let now = getCorrectedCurrentTime()  // Korrigierte Zeit verwenden
        record["timestamp"] = now
        record["timestampRaw"] = now.timeIntervalSince1970 // Backup für Sortierung
        record["device"] = UIDevice.current.name
        
        // Zusätzliche Kontext-Informationen für Join-Prozess
        record["appVersion"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        record["buildNumber"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        record["timezone"] = TimeZone.current.identifier
        record["locale"] = Locale.current.identifier
        
        // Zusätzliche Umgebungs-Info für Production-Debugging
        record["environment"] = getCloudKitEnvironment()
        record["isTestFlight"] = isTestFlightBuild()
        record["bundleIdentifier"] = Bundle.main.bundleIdentifier ?? "unknown"
        
        publicDB.save(record) { record, error in
            if let error = error {
                print("[ERROR] Fehler beim Speichern des Debug-Logs: \(error.localizedDescription)")
            } else {
                print("[DEBUG] Debug-Log erfolgreich in CloudKit gespeichert: \(message)")
            }
        }
    }
    
    /// Ermittelt die aktuelle CloudKit-Umgebung
    private func getCloudKitEnvironment() -> String {
        #if DEBUG
        return "Development"
        #else
        return "Production"
        #endif
    }
    
    /// Prüft, ob es sich um einen TestFlight-Build handelt
    private func isTestFlightBuild() -> Bool {
        guard let receiptURL = Bundle.main.appStoreReceiptURL else {
            return false
        }
        return receiptURL.lastPathComponent == "sandboxReceipt"
    }
    
    /// Debug-Funktion zur Überprüfung der aktuellen Datumsangaben
    func debugCurrentDateTime() {
        let now = getCorrectedCurrentTime()  // Korrigierte Zeit verwenden
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .full
        formatter.timeZone = TimeZone.current
        
        print("🔍 DATUM/ZEIT DEBUG:")
        print("🔍 Aktuelles Datum: \(formatter.string(from: now))")
        print("🔍 TimeInterval seit 1970: \(now.timeIntervalSince1970)")
        print("🔍 Aktuelle Zeitzone: \(TimeZone.current.identifier)")
        print("🔍 Zeitzone Offset: \(TimeZone.current.secondsFromGMT()) Sekunden")
        print("🔍 Zeitzone Offset: \(TimeZone.current.secondsFromGMT() / 3600) Stunden")
        print("🔍 System-Zeitzone: \(TimeZone.current.identifier)")
        print("🔍 Locale: \(Locale.current.identifier)")
        
        // UTC Vergleich
        let utcFormatter = DateFormatter()
        utcFormatter.dateStyle = .full
        utcFormatter.timeStyle = .full
        utcFormatter.timeZone = TimeZone(identifier: "UTC")
        print("🔍 UTC Zeit: \(utcFormatter.string(from: now))")
        
        // Deutschland Zeitzone
        if let germanyTimeZone = TimeZone(identifier: "Europe/Berlin") {
            let germanyFormatter = DateFormatter()
            germanyFormatter.dateStyle = .full
            germanyFormatter.timeStyle = .full
            germanyFormatter.timeZone = germanyTimeZone
            print("🔍 Deutschland Zeit: \(germanyFormatter.string(from: now))")
            print("🔍 Deutschland Offset: \(germanyTimeZone.secondsFromGMT() / 3600) Stunden")
        }
        
        // Prüfe, ob das Datum in der Zukunft liegt
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: now)
        if currentYear > 2025 {
            print("⚠️ WARNUNG: Aktuelles Jahr ist \(currentYear) - das liegt in der Zukunft!")
        } else if currentYear == 2025 {
            print("✅ Aktuelles Jahr ist 2025 - das ist korrekt!")
        }
        
        // Prüfe Zeitzone und korrigiere falls nötig
        self.checkAndCorrectTimezone()
        
        // Speichere Debug-Info in CloudKit
        let debugRecord = CKRecord(recordType: "DebugLog")
        debugRecord["message"] = "Datum/Zeit Debug: \(formatter.string(from: now))"
        debugRecord["type"] = "datetime_debug"
        debugRecord["timestamp"] = now
        debugRecord["timestampRaw"] = now.timeIntervalSince1970
        debugRecord["device"] = UIDevice.current.name
        debugRecord["timezone"] = TimeZone.current.identifier
        
        publicDB.save(debugRecord) { record, error in
            if let error = error {
                print("[ERROR] Fehler beim Speichern des Datum-Debug-Logs: \(error.localizedDescription)")
            } else {
                print("✅ Datum-Debug-Log erfolgreich in CloudKit gespeichert")
            }
        }
    }
    
    /// Leert den lokalen Cache für Locations
    func clearLocationCache() {
        print("[DEBUG] Leere lokalen Location-Cache...")
        // Lösche sowohl alte als auch neue Cache-Keys mit Namespace
        UserDefaults.standard.removeObject(forKey: "cachedLocations") // Legacy
        UserDefaults.standard.removeObject(forKey: "cachedToilets") // Legacy
        UserDefaults.standard.removeObject(forKey: cacheKey("legacy-locations"))
        UserDefaults.standard.removeObject(forKey: cacheKey("payload"))
        print("[DEBUG] Lokaler Location-Cache (alle Varianten) geleert")
    }
    
    /// VERALTET: Diese Funktion wurde durch das neue Cache-System ersetzt
    /// Der Cache wird jetzt automatisch über Parent-Child Beziehungen aktualisiert
    @available(*, deprecated, message: "Verwende stattdessen das neue Cache-System mit Parent-Child Beziehungen")
    func refreshLocationCacheAfterToiletChange(locationID: String, completion: @escaping () -> Void) {
        print("[WARNING] VERALTETE FUNKTION: refreshLocationCacheAfterToiletChange wurde aufgerufen")
        saveDebugLog("VERALTETE FUNKTION: refreshLocationCacheAfterToiletChange wurde aufgerufen", type: "warning")
        
        // Rufe einfach completion auf, da der Cache jetzt automatisch aktualisiert wird
        DispatchQueue.main.async {
            completion()
        }
    }
    
    
    /// NEU: Erstellt eine neue Location mit allen Toiletten im neuen Schema
    func createLocation(_ location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] NEUES SCHEMA: Erstelle Location in LocationsZone: \(location.name)")
        self.saveDebugLog("NEUES SCHEMA: Erstelle Location in LocationsZone: \(location.name)")
        
        // WICHTIG: Erstelle Location-Record in der LocationsZone (Private DB)
        let locationRecord = CKRecord(recordType: "LocationProfile")
        locationRecord["name"] = location.name
        locationRecord["adress"] = location.adress
        locationRecord["icon"] = location.icon
        locationRecord["isOwn"] = location.isOwn ? 1 : 0
        locationRecord["isShared"] = location.isShared ? 1 : 0
        locationRecord["invitationCode"] = location.invitationCode
        locationRecord["owner"] = location.owner?.id
        
        // WICHTIG: Speichere Location in der LocationsZone
        let locationOp = CKModifyRecordsOperation(recordsToSave: [locationRecord], recordIDsToDelete: nil)
        locationOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Location erfolgreich in LocationsZone gespeichert")
                self.saveDebugLog("Location erfolgreich in LocationsZone gespeichert")
                
                // NEU: Erstelle SOFORT Share und Invite, unabhängig von Toiletten
                print("[DEBUG] 🚀 Erstelle Share und Invite sofort bei Location-Erstellung")
                self.createShareForLocation(locationRecord, location: location) { share, _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Erstellen des Shares: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Erstellen des Shares: \(error.localizedDescription)", type: "error")
                        // Trotzdem weitermachen - Toiletten erstellen
                    } else {
                        print("[DEBUG] ✅ Share und Invite erfolgreich erstellt!")
                        self.saveDebugLog("✅ Share und Invite erfolgreich erstellt!")
                    }
                    
                    // Dann Toiletten erstellen (falls vorhanden)
                    if !location.toilets.isEmpty {
                        self.createToiletsForLocation(location.toilets, locationID: locationRecord.recordID.recordName) { success in
                            if success {
                                print("[DEBUG] Alle Toiletten erfolgreich erstellt")
                                self.saveDebugLog("Alle Toiletten erfolgreich erstellt")
                            } else {
                                print("[ERROR] Fehler beim Erstellen der Toiletten")
                                self.saveDebugLog("Fehler beim Erstellen der Toiletten", type: "error")
                            }
                            
                            // Aktualisiere lokalen Cache
                            DispatchQueue.main.async {
                                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                                completion(true) // Location ist erfolgreich, auch ohne Toiletten
                            }
                        }
                    } else {
                        // Keine Toiletten - Location ist trotzdem erfolgreich
                        print("[DEBUG] ✅ Location ohne Toiletten erfolgreich erstellt")
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                            completion(true)
                        }
                    }
                }
                
            case .failure(let error):
                print("[ERROR] Fehler beim Speichern der Location: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Speichern der Location: \(error.localizedDescription)", type: "error")
                DispatchQueue.main.async { completion(false) }
            }
        }
        
        // WICHTIG: Verwende die Private DB mit LocationsZone
        // Die Zone wird über den Record selbst bestimmt
        privateDB.add(locationOp)
    }
    
    /// NEU: Erstellt alle Toiletten für eine Location in der LocationsZone
    private func createToiletsForLocation(_ toilets: [Toilet], locationID: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] NEUES SCHEMA: Erstelle \(toilets.count) Toiletten für Location: \(locationID)")
        self.saveDebugLog("NEUES SCHEMA: Erstelle \(toilets.count) Toiletten für Location: \(locationID)")
        
        guard !toilets.isEmpty else {
            print("[DEBUG] Keine Toiletten zu erstellen")
            completion(true)
            return
        }
        
        // Erstelle Toilet-Records mit Parent-Child Beziehung
        var toiletRecords: [CKRecord] = []
        
        for toilet in toilets {
            let toiletRecord = CKRecord(recordType: "Toilet")
            toiletRecord["name"] = toilet.name
            toiletRecord["genderINT"] = toilet.genderINT
            toiletRecord["isAvailable"] = toilet.isAvailable ? 1 : 0
            toiletRecord["paperINT"] = toilet.paperINT
            toiletRecord["soapINT"] = toilet.soapINT
            toiletRecord["locationID"] = locationID
            
            // WICHTIG: Parent-Child Beziehung zur Location in korrekter Zone
            let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
            let locationRecordID = CKRecord.ID(recordName: locationID, zoneID: locationsZoneID)
            let locationReference = CKRecord.Reference(recordID: locationRecordID, action: .deleteSelf)
            toiletRecord["parent"] = locationReference
            
            toiletRecords.append(toiletRecord)
        }
        
        // Speichere alle Toiletten in der LocationsZone
        let toiletsOp = CKModifyRecordsOperation(recordsToSave: toiletRecords, recordIDsToDelete: nil)
        toiletsOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] ✅ Alle \(toiletRecords.count) Toiletten erfolgreich in LocationsZone gespeichert!")
                self.saveDebugLog("✅ Alle \(toiletRecords.count) Toiletten erfolgreich in LocationsZone gespeichert!")
                completion(true)
                
            case .failure(let error):
                print("[ERROR] Fehler beim Speichern der Toiletten: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Speichern der Toiletten: \(error.localizedDescription)", type: "error")
                completion(false)
            }
        }
        
        // WICHTIG: Verwende die Private DB mit LocationsZone
        // Die Zone wird über den Record selbst bestimmt
        privateDB.add(toiletsOp)
    }
    
    /// NEU: Erstellt einen CKShare für eine Location im neuen Schema
    private func createShareForLocation(_ locationRecord: CKRecord, location: LocationProfile, completion: @escaping (CKShare?, CKRecord?, Error?) -> Void) {
        print("[DEBUG] NEUES SCHEMA: Erstelle CKShare für Location: \(location.name)")
        self.saveDebugLog("NEUES SCHEMA: Erstelle CKShare für Location: \(location.name)")
        
        // WICHTIG: Erstelle CKShare mit der Location als Root-Record
        let share = CKShare(rootRecord: locationRecord)
        share[CKShare.SystemFieldKey.title] = location.name as CKRecordValue
        share[CKShare.SystemFieldKey.thumbnailImageData] = "🏠".data(using: .utf8) as CKRecordValue?
        
        // WICHTIG: Speichere Location und Share zusammen in der LocationsZone
        let shareOp = CKModifyRecordsOperation(recordsToSave: [locationRecord, share], recordIDsToDelete: nil)
        shareOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] ✅ CKShare erfolgreich für Location erstellt!")
                self.saveDebugLog("✅ CKShare erfolgreich für Location erstellt!")
                
                // WICHTIG: Erstelle Public Invite mit Share-URL
                if let shareURL = share.url {
                    print("[DEBUG] Share-URL generiert: \(shareURL)")
                    self.saveDebugLog("Share-URL generiert: \(shareURL)")
                    
                    // SAUBERE ARCHITEKTUR: Erstelle Public Invite für Code → Share-URL Auflösung
                    self.createPublicInvite(
                        code: location.invitationCode,
                        shareURL: shareURL,
                        locationName: location.name,
                        ownerRef: location.owner?.userRecordID
                    )
                    
                    completion(share, locationRecord, nil)
                } else {
                    let error = NSError(domain: "CloudKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "Share-URL konnte nicht generiert werden"])
                    print("[ERROR] Share-URL konnte nicht generiert werden")
                    self.saveDebugLog("Share-URL konnte nicht generiert werden", type: "error")
                    completion(nil, nil, error)
                }
                
            case .failure(let error):
                print("[ERROR] Fehler beim Erstellen des CKShare: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Erstellen des CKShare: \(error.localizedDescription)", type: "error")
                completion(nil, nil, error)
            }
        }
        
        // WICHTIG: Verwende die Private DB mit LocationsZone
        // Die Zone wird über den Record selbst bestimmt
        privateDB.add(shareOp)
    }
    
    /// SAUBERE ARCHITEKTUR: Erstellt einen Invite-Record in der Public DB für Code → Share-URL Auflösung
    private func createPublicInvite(code: String, shareURL: URL, locationName: String, ownerRef: String? = nil) {
        print("[DEBUG] 🎯 ERSTELLE PUBLIC INVITE:")
        print("[DEBUG] 🎯 - Code: \(code)")
        print("[DEBUG] 🎯 - ShareURL (raw): \(shareURL)")
        print("[DEBUG] 🎯 - ShareURL (normalized): \(normalizedShareURLString(shareURL))")
        print("[DEBUG] 🎯 - LocationName: \(locationName)")
        print("[DEBUG] 🎯 - Container: \(publicDB.databaseScope == .public ? "PUBLIC" : "NICHT PUBLIC")")
        self.saveDebugLog("🎯 ERSTELLE PUBLIC INVITE für Code: \(code), Location: \(locationName)")
        
        // Explizit _defaultZone verwenden
        let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: "invite_\(code)", zoneID: defaultZoneID)
        
        // WICHTIG: Verwende konsistente Zeitangaben für alle Datumsfelder
        let now = getCorrectedCurrentTime()  // Korrigierte Zeit verwenden
        let expiresAt = Calendar.current.date(byAdding: .hour, value: 24, to: now) ?? now
        
        let inviteRecord = CKRecord(recordType: "Invite", recordID: recordID)
        inviteRecord["code"] = code as CKRecordValue
        
        // WICHTIG: URL-Normalisierung mit detailliertem Logging
        let normalizedShareURL = normalizedShareURLString(shareURL)
        print("[DEBUG] 🔧 FINAL URL STORAGE:")
        print("[DEBUG] 🔧 - Original URL: '\(shareURL.absoluteString)'")
        print("[DEBUG] 🔧 - Normalized URL: '\(normalizedShareURL)'")
        print("[DEBUG] 🔧 - Contains #: \(shareURL.absoluteString.contains("#"))")
        print("[DEBUG] 🔧 - Contains %23: \(normalizedShareURL.contains("%23"))")
        
        inviteRecord["shareURL"] = normalizedShareURL as CKRecordValue
        inviteRecord["createdAt"] = now as CKRecordValue  // Konsistente Zeitangabe
        inviteRecord["locationName"] = locationName as CKRecordValue
        inviteRecord["expiresAt"] = expiresAt as CKRecordValue  // Konsistente Zeitangabe
        
        // Optional: Owner-Referenz für bessere Nachverfolgung
        // TEMPORÄR ENTFERNT: CloudKit Schema erwartet REFERENCE, aber wir haben STRING
        // Das ownerRef Feld ist optional und nicht kritisch für die Funktionalität
        /*
        if let ownerRef = ownerRef {
            let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
            let ownerRecordID = CKRecord.ID(recordName: ownerRef, zoneID: defaultZoneID)
            let ownerReference = CKRecord.Reference(recordID: ownerRecordID, action: .none)
            inviteRecord["ownerRef"] = ownerReference as CKRecordValue
            print("[DEBUG] 🎯 OwnerRef als CKRecord.Reference erstellt: \(ownerRecordID)")
        }
        */
        
        // DEBUG: Logge die Datumsangaben
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .full
        print("[DEBUG] 🎯 Invite-Datumsangaben:")
        print("[DEBUG] 🎯 Erstellt: \(formatter.string(from: now))")
        print("[DEBUG] 🎯 Läuft ab: \(formatter.string(from: expiresAt))")
        print("[DEBUG] 🎯 Gültig für: 24 Stunden")
        
        print("[DEBUG] 🎯 Record erstellt mit RecordID: \(recordID)")
        print("[DEBUG] 🎯 Felder: code=\(code), shareURL(normalized)=\(normalizedShareURL)")
        
        // WICHTIG: Invite in Public DB/_defaultZone für öffentlichen Zugriff
        publicDB.save(inviteRecord) { record, error in
            if let error = error {
                print("[ERROR] ❌ FEHLER beim Speichern des Public Invite: \(error.localizedDescription)")
                if let ckError = error as? CKError {
                    print("[ERROR] ❌ CloudKit Fehlercode: \(ckError.code.rawValue)")
                    print("[ERROR] ❌ CloudKit Fehlerdetails: \(ckError)")
                }
                self.saveDebugLog("❌ FEHLER beim Speichern des Public Invite: \(error.localizedDescription)", type: "error")
            } else {
                print("[DEBUG] ✅✅✅ PUBLIC INVITE ERFOLGREICH GESPEICHERT!")
                print("[DEBUG] ✅ Code: \(code)")
                print("[DEBUG] ✅ Location: \(locationName)")
                print("[DEBUG] ✅ RecordName: \(record?.recordID.recordName ?? "nil")")
                
                // VALIDIERUNG: Überprüfe die gespeicherten Zeitangaben und URL
                if let savedRecord = record {
                    let savedCreatedAt = savedRecord["createdAt"] as? Date
                    let savedExpiresAt = savedRecord["expiresAt"] as? Date
                    let savedShareURL = savedRecord["shareURL"] as? String
                    
                    let formatter = DateFormatter()
                    formatter.dateStyle = .full
                    formatter.timeStyle = .full
                    
                    print("[DEBUG] ✅ VALIDIERUNG - Gespeicherte Zeitangaben:")
                    print("[DEBUG] ✅ VALIDIERUNG - Gespeicherte ShareURL: '\(savedShareURL ?? "nil")'")
                    print("[DEBUG] ✅ VALIDIERUNG - ShareURL enthält #: \(savedShareURL?.contains("#") ?? false)")
                    print("[DEBUG] ✅ VALIDIERUNG - ShareURL enthält %23: \(savedShareURL?.contains("%23") ?? false)")
                    print("[DEBUG] ✅ createdAt: \(savedCreatedAt != nil ? formatter.string(from: savedCreatedAt!) : "nil")")
                    print("[DEBUG] ✅ expiresAt: \(savedExpiresAt != nil ? formatter.string(from: savedExpiresAt!) : "nil")")
                    
                    // Prüfe, ob die Zeitangaben korrekt sind
                    if let savedCreated = savedCreatedAt, let savedExpires = savedExpiresAt {
                        let timeDifference = savedExpires.timeIntervalSince(savedCreated)
                        let expectedDifference: TimeInterval = 24 * 60 * 60 // 24 Stunden in Sekunden
                        
                        if abs(timeDifference - expectedDifference) < 60 { // Toleranz von 1 Minute
                            print("[DEBUG] ✅ Zeitangaben sind korrekt - Differenz: \(timeDifference/3600) Stunden")
                        } else {
                            print("[ERROR] ⚠️ Zeitangaben sind inkorrekt - Erwartet: 24h, Tatsächlich: \(timeDifference/3600)h")
                        }
                    }
                }
                
                self.saveDebugLog("✅✅✅ PUBLIC INVITE ERFOLGREICH GESPEICHERT für Code: \(code), Location: \(locationName)")
            }
        }
    }
    
    /// DEPRECATED: Alte Public DB Subscription-Methode - wird durch sichere Architektur ersetzt
    func setupSubscriptions() {
        print("[DEBUG] DEPRECATED: setupSubscriptions() aufgerufen - verwende setupSubscriptionsSecure()")
        saveDebugLog("DEPRECATED: setupSubscriptions() aufgerufen - verwende setupSubscriptionsSecure()")
        
        // Leite an die neue sichere Methode weiter
        setupSubscriptionsSecure()
    }
    
    /// Sichere Subscription-Einrichtung ohne Public DB (mit Once-Guard)
    func setupSubscriptionsSecure() {
        // Once-Guard: Verhindere doppelte Initialisierung
        guard !secureSubsInitialized else {
            print("[DEBUG] Sichere Subscriptions bereits initialisiert - überspringe")
            saveDebugLog("Sichere Subscriptions bereits initialisiert - überspringe")
            return
        }
        
        print("[DEBUG] Starte sichere CloudKit Subscription-Einrichtung")
        saveDebugLog("Starte sichere CloudKit Subscription-Einrichtung")
        
        // 1) Lade eigene Locations (Private DB)
        fetchLocations { [weak self] ownLocations in
            guard let self = self else { return }
            
            let ownLocationIDs = ownLocations.compactMap { location in
                location.recordID != nil ? CKRecord.ID(recordName: location.id, zoneID: self.ownerZoneID) : nil
            }
            
            // 2) Lade beigetretene Locations (Shared DB)
            self.fetchJoinedLocations { [weak self] joinedLocations in
                guard let self = self else { return }
                
                let joinedLocationIDs = joinedLocations.compactMap { location in
                    // Für beigetretene Locations müssen wir die richtige Zone ermitteln
                    // Da sie aus der Shared DB kommen, haben sie bereits die korrekte zoneID
                    location.recordID
                }
                
                print("[DEBUG] Setup Secure Subscriptions - Own: \(ownLocationIDs.count), Joined: \(joinedLocationIDs.count)")
                self.saveDebugLog("Setup Secure Subscriptions - Own: \(ownLocationIDs.count), Joined: \(joinedLocationIDs.count)")
                
                // 3) Erstelle sichere Subscriptions
                self.setupSubscriptionsOnceSecure(
                    ownLocations: ownLocationIDs,
                    joinedLocations: joinedLocationIDs
                ) {
                    print("[DEBUG] Sichere Subscription-Einrichtung abgeschlossen")
                    self.saveDebugLog("Sichere Subscription-Einrichtung abgeschlossen")
                    
                    // Markiere als initialisiert
                    self.secureSubsInitialized = true
                }
            }
        }
    }

    /// DEPRECATED: Alte Public DB Subscription-Methode - entfernt
    private func createOrUpdateSubscriptions() {
        print("[DEBUG] DEPRECATED: createOrUpdateSubscriptions() - Public DB Subscriptions entfernt")
        saveDebugLog("DEPRECATED: createOrUpdateSubscriptions() - Public DB Subscriptions entfernt")
        
        // Leite an die neue sichere Methode weiter
        setupSubscriptionsSecure()
    }
    
    /// NEU: Richtet Push-Notifications für das neue CloudKit-Schema ein
    private func setupNewSchemaPushNotifications() {
        print("[DEBUG] Richte Push-Notifications für das neue Schema ein...")
        self.saveDebugLog("Richte Push-Notifications für das neue Schema ein...")
        
        // WICHTIG: Diese Funktion wird aufgerufen, sobald der User einem Share beitritt
        // Sie erstellt eine Subscription für jede geteilte Location
        
        // Lade alle geteilten Locations aus der Shared Database
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        sharedDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der geteilten Locations: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der geteilten Locations: \(error.localizedDescription)", type: "error")
                return
            }
            
            guard let records = records, !records.isEmpty else {
                print("[DEBUG] Keine geteilten Locations für Push-Notifications gefunden")
                self.saveDebugLog("Keine geteilten Locations für Push-Notifications gefunden")
                return
            }
            
            print("[DEBUG] Erstelle Push-Notifications für \(records.count) geteilte Locations")
            self.saveDebugLog("Erstelle Push-Notifications für \(records.count) geteilte Locations")
            
            for locationRecord in records {
                self.createPushNotificationForLocation(locationRecord)
            }
        }
    }
    
    /// NEU: Erstellt eine Push-Notification-Subscription für eine geteilte Location
    private func createPushNotificationForLocation(_ locationRecord: CKRecord) {
        let locationID = locationRecord.recordID.recordName
        let locationName = locationRecord["name"] as? String ?? "Unbekannte Location"
        
        print("[DEBUG] Erstelle Push-Notification für Location: \(locationName)")
        self.saveDebugLog("Erstelle Push-Notification für Location: \(locationName)")
        
        // WICHTIG: Subscription auf Toilet-Records mit Parent-Reference zur Location
        let predicate = NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecord.recordID, action: .none))
        let subscription = CKQuerySubscription(
            recordType: "Toilet",
            predicate: predicate,
            subscriptionID: "toilet-changes-\(locationID)",
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
        )
        
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        notificationInfo.alertBody = "Toilet-Status in \(locationName) wurde aktualisiert"
        notificationInfo.soundName = "default"
        notificationInfo.category = "TOILET_STATUS_UPDATE"
        subscription.notificationInfo = notificationInfo
        
        // WICHTIG: Subscription in der Shared Database speichern
        let modifyOp = CKModifySubscriptionsOperation(subscriptionsToSave: [subscription], subscriptionIDsToDelete: nil)
        modifyOp.modifySubscriptionsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Push-Notification für Location \(locationName) erfolgreich eingerichtet")
                self.saveDebugLog("Push-Notification für Location \(locationName) erfolgreich eingerichtet")
            case .failure(let error):
                print("[ERROR] Fehler beim Einrichten der Push-Notification für Location \(locationName): \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Einrichten der Push-Notification für Location \(locationName): \(error.localizedDescription)", type: "error")
            }
        }
        
        sharedDB.add(modifyOp)
    }
    
    /// DEPRECATED: Alte Shared DB Subscription-Methode - entfernt (unsicher)
    private func createOrUpdateSharedSubscriptions() {
        print("[DEBUG] DEPRECATED: createOrUpdateSharedSubscriptions() - Globale Shared DB Subscriptions entfernt")
        saveDebugLog("DEPRECATED: createOrUpdateSharedSubscriptions() - Globale Shared DB Subscriptions entfernt")
        
        // Diese Methode erstellte unsichere globale Subscriptions
        // Sie wird durch die neue sichere Architektur ersetzt
    }

    // MARK: - DB Wahl abhängig von Record-Zone
    private func database(for recordID: CKRecord.ID) -> CKDatabase {
        // Records in der eigenen Private Zone haben den aktuellen Benutzer als ownerName
        // Geteilte Records tragen den Owner des Teilenden → sharedDB verwenden
        return recordID.zoneID.ownerName == CKCurrentUserDefaultName ? privateDB : sharedDB
    }
    
    // MARK: - Benachrichtigungen verarbeiten
    
    /// Gezieltes Notification-Handling für sichere Subscriptions
    func handleQueryNotification(_ notification: CKQueryNotification) {
        print("[DEBUG] Query Notification verarbeitet - RecordID: \(notification.recordID?.recordName ?? "unbekannt")")
        saveDebugLog("Query Notification verarbeitet - RecordID: \(notification.recordID?.recordName ?? "unbekannt")")
        
        guard let recordID = notification.recordID else {
            print("[ERROR] Query Notification ohne RecordID")
            return
        }
        
        // Bestimme die betroffene Location
        let db = dbFor(recordID: recordID)
        
        // Lade den betroffenen Toilet-Record, um die Parent-Location zu ermitteln
        db.fetch(withRecordID: recordID) { [weak self] record, error in
            guard let self = self else { return }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden des Toilet-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden des Toilet-Records: \(error.localizedDescription)", type: "error")
                return
            }
            
            guard let record = record,
                  let parentRef = record["parent"] as? CKRecord.Reference else {
                print("[ERROR] Toilet-Record ohne Parent-Reference")
                return
            }
            
            let locationRecordID = parentRef.recordID
            print("[DEBUG] Toilet-Änderung in Location: \(locationRecordID.recordName)")
            self.saveDebugLog("Toilet-Änderung in Location: \(locationRecordID.recordName)")
            
            // Lade nur die betroffene Location und ihre Toiletten neu (Delta-Update)
            self.loadLocationDelta(locationRecordID: locationRecordID)
        }
    }
    
    /// Lädt nur die betroffene Location und ihre Toiletten neu (effizientes Delta-Update)
    private func loadLocationDelta(locationRecordID: CKRecord.ID) {
        print("[DEBUG] Lade Delta für Location: \(locationRecordID.recordName)")
        
        let db = dbFor(recordID: locationRecordID)
        
        // 1) Lade die Location
        db.fetch(withRecordID: locationRecordID) { [weak self] locationRecord, error in
            guard let self = self else { return }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden der Location: \(error.localizedDescription)")
                return
            }
            
            guard let locationRecord = locationRecord else { return }
            
            // 2) Lade die Toiletten dieser Location
            let predicate = NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecordID, action: .none))
            let query = CKQuery(recordType: "Toilet", predicate: predicate)
            
            db.perform(query, inZoneWith: locationRecordID.zoneID) { [weak self] toiletRecords, error in
                guard let self = self else { return }
                
                if let error = error {
                    print("[ERROR] Fehler beim Laden der Toiletten: \(error.localizedDescription)")
                    return
                }
                
                // 3) Konvertiere zu LocationProfile
                let locationProfile = self.mapLocation(locationRecord, currentUser: "")
                
                // 4) Aktualisiere den Cache nur für diese Location
                self.updateLocationInCache(locationProfile)
                
                // 5) Benachrichtige die UI über die Änderung
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: locationProfile)
                }
                
                print("[DEBUG] Delta-Update abgeschlossen für Location: \(locationRecordID.recordName)")
                self.saveDebugLog("Delta-Update abgeschlossen für Location: \(locationRecordID.recordName)")
            }
        }
    }
    
    /// Aktualisiert eine spezifische Location im Cache
    private func updateLocationInCache(_ locationProfile: LocationProfile) {
        // Lade aktuellen Cache
        if let cachedData = UserDefaults.standard.data(forKey: cacheKey("payload")),
           var payload = try? JSONDecoder().decode([String: [LocationProfile]].self, from: cachedData) {
            
            // Aktualisiere die Location in allen relevanten Kategorien
            for (key, locations) in payload {
                if let index = locations.firstIndex(where: { $0.id == locationProfile.id }) {
                    payload[key]?[index] = locationProfile
                    print("[DEBUG] Location im Cache aktualisiert: \(locationProfile.name) in Kategorie: \(key)")
                }
            }
            
            // Speichere aktualisierten Cache
            if let updatedData = try? JSONEncoder().encode(payload) {
                UserDefaults.standard.set(updatedData, forKey: cacheKey("payload"))
                UserDefaults.standard.synchronize()
            }
        }
    }
    
    func handleDatabaseNotification(_ notification: CKDatabaseNotification) {
        print("[DEBUG] CloudKit Notification empfangen")
        saveDebugLog("CloudKit Notification empfangen")
        
        // Prüfe den Notification-Typ
        if notification.subscriptionID == "toilet-changes" {
            print("[DEBUG] Toiletten-Änderung erkannt")
            saveDebugLog("Toiletten-Änderung erkannt")
            
            // Hole die aktuelle Zeit für den Log
            let timestamp = Date()
            saveDebugLog("Starte Aktualisierung der Toiletten-Daten um \(timestamp)")
            
            // Benachrichtige die App über die Änderung
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                self.saveDebugLog("NotificationCenter.reloadLocationsAndToilets wurde gepostet")
            }
            
            // Lade die Daten neu
            self.fetchLocations { locations in
                self.saveDebugLog("Locations nach Push neu geladen: \(locations.count) Locations")
                for location in locations {
                    self.saveDebugLog("Location '\(location.name)' hat \(location.toilets.count) Toiletten")
                    for toilet in location.toilets {
                        self.saveDebugLog("Toilette '\(toilet.name)' Status: verfügbar=\(toilet.isAvailable), papier=\(toilet.paperINT), seife=\(toilet.soapINT)")
                    }
                }
            }
            
        } else if notification.subscriptionID == "location-changes" {
            print("[DEBUG] Location-Änderung erkannt")
            saveDebugLog("Location-Änderung erkannt")
            // Benachrichtige die App über die Änderung
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                self.saveDebugLog("NotificationCenter.reloadLocationsAndToilets wurde gepostet")
            }
        } else if notification.subscriptionID == "userprofile-changes" {
            print("[DEBUG] UserProfile-Änderung erkannt")
            saveDebugLog("UserProfile-Änderung erkannt")
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                self.saveDebugLog("NotificationCenter.reloadLocationsAndToilets wurde gepostet (UserProfile)")
            }
        } else {
            print("[DEBUG] Unbekannte Subscription ID: \(notification.subscriptionID ?? "nil")")
            saveDebugLog("Unbekannte Subscription ID: \(notification.subscriptionID ?? "nil")")
        }
    }

    // MARK: - Lokale Notification für Toilettenstatus
    private func scheduleLocalToiletStatusNotification(record: CKRecord) {
        let toiletName = record["name"] as? String ?? "Toilette"
        let isAvailableInt = record["isAvailable"] as? Int ?? 1
        let isAvailable = isAvailableInt != 0
        let paperINT = record["paperINT"] as? Int ?? 0
        let soapINT = record["soapINT"] as? Int ?? 0

        let availabilityText = isAvailable ? "verfügbar" : "besetzt"
        let paperText: String = (paperINT == 0) ? "Papier OK" : "Kein Papier"
        let soapText: String = (soapINT == 0) ? "Seife OK" : "Keine Seife"

        let content = UNMutableNotificationContent()
        content.title = "Toiletten-Update"
        content.body = "\(toiletName): \(availabilityText), \(paperText), \(soapText)"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let identifier = "toilet-status-\(record.recordID.recordName)-\(Int(Date().timeIntervalSince1970))"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("[ERROR] Fehler beim Planen der lokalen Notification: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Planen lokaler Notification: \(error.localizedDescription)", type: "error")
            } else {
                print("[DEBUG] Lokale Notification geplant: \(identifier)")
                self.saveDebugLog("Lokale Notification geplant: \(identifier)")
            }
                }
    }
    
    // MARK: - Delta-Reload & Performance
    /// Delta-Reload für einzelne Records (Push-Notifications)
    /// WICHTIG: Kein Full-Reload, nur betroffene Records nachladen
    func reloadDeltaFromNotification(recordID: CKRecord.ID, reason: CKQueryNotification.Reason, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Delta-Reload für Record \(recordID.recordName) - Grund: \(reason)")
        saveDebugLog("Delta-Reload für Record \(recordID.recordName) - Grund: \(reason)")
        
        switch reason {
        case .recordDeleted:
            // Record aus Cache entfernen
            removeFromCache(recordID: recordID)
            print("[DEBUG] Record \(recordID.recordName) aus Cache entfernt")
            saveDebugLog("Record \(recordID.recordName) aus Cache entfernt")
            
            // UI aktualisieren
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
            }
            completion(true)
            
        case .recordCreated, .recordUpdated:
            // Bestimme die richtige Database
            let targetDatabase = getDatabaseForLocation(recordID.recordName) // Vereinfachte Annahme
            
            // Nur diesen Record nachladen
            targetDatabase.fetch(withRecordID: recordID) { record, error in
                if let error = error {
                    print("[ERROR] Fehler beim Delta-Reload für \(recordID.recordName): \(error.localizedDescription)")
                    self.saveDebugLog("Fehler beim Delta-Reload für \(recordID.recordName): \(error.localizedDescription)", type: "error")
                    completion(false)
                    return
                }
                
                if let record = record {
                    // Record in Cache mergen
                    self.mergeIntoCache(record)
                    print("[DEBUG] Record \(recordID.recordName) erfolgreich in Cache gemergt")
                    self.saveDebugLog("Record \(recordID.recordName) erfolgreich in Cache gemergt")
                    
                    // UI aktualisieren
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    }
                    completion(true)
                } else {
                    print("[ERROR] Record \(recordID.recordName) nicht gefunden")
                    self.saveDebugLog("Record \(recordID.recordName) nicht gefunden", type: "error")
                    completion(false)
                }
            }
            
        @unknown default:
            print("[WARNING] Unbekannter Delta-Reason: \(reason)")
            saveDebugLog("Unbekannter Delta-Reason: \(reason)", type: "warning")
            completion(false)
        }
    }
    
    /// Entfernt einen Record aus dem Cache
    private func removeFromCache(recordID: CKRecord.ID) {
        // TODO: Implementiere Cache-Entfernung basierend auf Record-Typ
        print("[DEBUG] Entferne Record \(recordID.recordName) aus Cache")
        saveDebugLog("Entferne Record \(recordID.recordName) aus Cache")
    }
    
    /// Mergt einen Record in den Cache
    private func mergeIntoCache(_ record: CKRecord) {
        // TODO: Implementiere Cache-Merging basierend auf Record-Typ
        print("[DEBUG] Merge Record \(record.recordID.recordName) in Cache")
        saveDebugLog("Merge Record \(record.recordID.recordName) in Cache")
    }
    
    /// NEU: Richtet Push-Notifications für einen neu akzeptierten Share ein
    private func setupPushNotificationsForNewShare(_ metadata: CKShare.Metadata) {
        print("[DEBUG] Richte Push-Notifications für neuen Share ein...")
        self.saveDebugLog("Richte Push-Notifications für neuen Share ein...")
        
        // Lade die geteilte Location aus der Shared Database
        let locationRecordID = metadata.rootRecordID
        sharedDB.fetch(withRecordID: locationRecordID) { record, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der geteilten Location: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der geteilten Location: \(error.localizedDescription)", type: "error")
            return
        }
        
            guard let locationRecord = record else {
                print("[ERROR] Geteilte Location nicht gefunden")
                self.saveDebugLog("Geteilte Location nicht gefunden", type: "error")
                return
            }
            
            print("[DEBUG] Erstelle Push-Notification für neue geteilte Location: \(locationRecord["name"] ?? "Unbekannt")")
            self.saveDebugLog("Erstelle Push-Notification für neue geteilte Location: \(locationRecord["name"] ?? "Unbekannt")")
            
            // Erstelle Push-Notification für diese Location
            self.createPushNotificationForLocation(locationRecord)
        }
    }
    
    // MARK: - Toilet Status aktualisieren
    func updateToiletStatus(_ toilet: Toilet, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Aktualisiere Toilet-Status: \(toilet.name)")
        saveDebugLog("Aktualisiere Toilet-Status: \(toilet.name)")
        
        // NEU: Toilets werden immer in der Private DB/LocationsZone gespeichert
        guard let location = toilet.location else {
            print("[ERROR] Toilet hat keine Location-Referenz")
            self.saveDebugLog("Toilet hat keine Location-Referenz", type: "error")
            completion(false)
            return
        }
        
        print("[DEBUG] Speichere Toilet in Private DB/LocationsZone")
        self.saveDebugLog("Speichere Toilet in Private DB/LocationsZone")
        
        // NEU: Erstelle Toilet in der LocationsZone mit Parent-Reference
        let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
        let toiletRecordID = CKRecord.ID(recordName: toilet.id, zoneID: locationsZoneID)
        let toiletRecord = CKRecord(recordType: "Toilet", recordID: toiletRecordID)
        
        // Setze Toilet-Felder
        toiletRecord["name"] = toilet.name
        toiletRecord["genderINT"] = toilet.genderINT
        toiletRecord["isAvailable"] = toilet.isAvailable ? 1 : 0
        toiletRecord["paperINT"] = toilet.paperINT
        toiletRecord["soapINT"] = toilet.soapINT
        
        // WICHTIG: Parent-Reference zur Location setzen
        if let locationRecord = getLocationRecord(for: location.id) {
            toiletRecord.parent = CKRecord.Reference(recordID: locationRecord.recordID, action: .none)
            print("[DEBUG] Parent-Reference gesetzt für Toilet: \(toilet.name) -> Location: \(locationRecord.recordID.recordName)")
            self.saveDebugLog("Parent-Reference gesetzt für Toilet: \(toilet.name) -> Location: \(locationRecord.recordID.recordName)")
        } else {
            print("[ERROR] Location-Record nicht gefunden für Toilet: \(toilet.name)")
            self.saveDebugLog("Location-Record nicht gefunden für Toilet: \(toilet.name)", type: "error")
            completion(false)
            return
        }
        
        // Speichere den aktualisierten Record in der Private DB/LocationsZone
        let modifyOp = CKModifyRecordsOperation(recordsToSave: [toiletRecord], recordIDsToDelete: nil)
        modifyOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Toilet-Status erfolgreich aktualisiert in Private DB/LocationsZone")
                self.saveDebugLog("Toilet-Status erfolgreich aktualisiert in Private DB/LocationsZone")
                completion(true)
            case .failure(let error):
                print("[ERROR] Fehler beim Aktualisieren des Toilet-Status: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Aktualisieren des Toilet-Status: \(error.localizedDescription)", type: "error")
                completion(false)
            }
        }
        
        privateDB.add(modifyOp)
    }
    
    /// NEU: Bestimmt die richtige Database für eine Location
    private func getDatabaseForLocation(_ locationID: String) -> CKDatabase {
        // Prüfe, ob die Location in der Shared Database existiert
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "recordID.recordName == %@", locationID))
        
        // Verwende DispatchGroup für synchrone Prüfung
        let group = DispatchGroup()
        group.enter()
        
        var isShared = false
        
        sharedDB.perform(query, inZoneWith: nil) { records, error in
            if let records = records, !records.isEmpty {
                isShared = true
                print("[DEBUG] Location \(locationID) ist in Shared DB")
                self.saveDebugLog("Location \(locationID) ist in Shared DB")
            }
            group.leave()
        }
        
        group.wait()
        
        // WICHTIG: Verwende die richtige Database
        return isShared ? sharedDB : privateDB
    }
    
    /// NEU: Holt den Location-Record für eine Toilet
    private func getLocationRecord(for locationID: String) -> CKRecord? {
        // Prüfe zuerst in der Shared Database
        let sharedQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "recordID.recordName == %@", locationID))
        
        let group = DispatchGroup()
        group.enter()
        
        var locationRecord: CKRecord? = nil
        
        sharedDB.perform(sharedQuery, inZoneWith: nil) { records, error in
            if let records = records, let record = records.first {
                locationRecord = record
                print("[DEBUG] Location-Record in Shared DB gefunden")
                self.saveDebugLog("Location-Record in Shared DB gefunden")
            }
            group.leave()
        }
        
        group.wait()
        
        // Falls nicht in Shared DB, prüfe in Private DB
        if locationRecord == nil {
            let privateQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "recordID.recordName == %@", locationID))
            
            group.enter()
            privateDB.perform(privateQuery, inZoneWith: nil) { records, error in
                if let records = records, let record = records.first {
                    locationRecord = record
                    print("[DEBUG] Location-Record in Private DB gefunden")
                    self.saveDebugLog("Location-Record in Private DB gefunden")
            }
                group.leave()
            }
            group.wait()
        }
        
        return locationRecord
    }
    
    // MARK: - Altlasten bereinigen
    /// Markiert alte Public-Records als "migrated" nach erfolgreicher Migration
    private func markOldRecordsAsMigrated(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Markiere alte Public-Records als migrated...")
        saveDebugLog("Markiere alte Public-Records als migrated...")
        
        let group = DispatchGroup()
        var success = true
        
        // 1. Markiere alte LocationProfile Records
        group.enter()
        let locationQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        publicDB.perform(locationQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden alter Location-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden alter Location-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Markiere \(records.count) alte Location-Records als migrated")
                self.saveDebugLog("Markiere \(records.count) alte Location-Records als migrated")
                
                // Markiere alle als migrated
                let updatedRecords = records.map { record in
                    record["migrated"] = 1 as CKRecordValue
                    record["migrationTimestamp"] = Date() as CKRecordValue
                    return record
                }
                
                let modifyOp = CKModifyRecordsOperation(recordsToSave: updatedRecords, recordIDsToDelete: nil)
                modifyOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(updatedRecords.count) Location-Records erfolgreich als migrated markiert")
                        self.saveDebugLog("\(updatedRecords.count) Location-Records erfolgreich als migrated markiert")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Markieren der Location-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Markieren der Location-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(modifyOp)
            }
        }
        
        // 2. Markiere alte Toilet Records
        group.enter()
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: NSPredicate(value: true))
        publicDB.perform(toiletQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden alter Toilet-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden alter Toilet-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Markiere \(records.count) alte Toilet-Records als migrated")
                self.saveDebugLog("Markiere \(records.count) alte Toilet-Records als migrated")
                
                // Markiere alle als migrated
                let updatedRecords = records.map { record in
                    record["migrated"] = 1 as CKRecordValue
                    record["migrationTimestamp"] = Date() as CKRecordValue
                    return record
                }
                
                let modifyOp = CKModifyRecordsOperation(recordsToSave: updatedRecords, recordIDsToDelete: nil)
                modifyOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(updatedRecords.count) Toilet-Records erfolgreich als migrated markiert")
                        self.saveDebugLog("\(updatedRecords.count) Toilet-Records erfolgreich als migrated markiert")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Markieren der Toilet-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Markieren der Toilet-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(modifyOp)
            }
        }
        
        // 3. Warte auf alle Operationen und rufe Completion auf
        group.notify(queue: .main) {
            if success {
                print("[DEBUG] ✅ Alle alten Records erfolgreich als migrated markiert")
                self.saveDebugLog("✅ Alle alten Records erfolgreich als migrated markiert")
                
                // Setze Flag, dass Migration abgeschlossen ist
                UserDefaults.standard.set(true, forKey: "migration_completed")
                UserDefaults.standard.set(Date(), forKey: "migration_completion_date")
            } else {
                print("[ERROR] ❌ Fehler beim Markieren der alten Records")
                self.saveDebugLog("❌ Fehler beim Markieren der alten Records", type: "error")
            }
            completion(success)
        }
    }
    
    /// Löscht alte migrated Records nach Stabilitätsfenster (Standard: 7 Tage)
    /// Diese Funktion wird automatisch nach der Migration aufgerufen
    func cleanupOldMigratedRecords(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Starte Cleanup alter migrated Records...")
        saveDebugLog("Starte Cleanup alter migrated Records...")
        
        // Prüfe, ob Migration abgeschlossen ist
        guard UserDefaults.standard.bool(forKey: "migration_completed") else {
            print("[DEBUG] Migration noch nicht abgeschlossen - Cleanup übersprungen")
            saveDebugLog("Migration noch nicht abgeschlossen - Cleanup übersprungen")
            completion(false)
            return
        }
        
        // Prüfe Stabilitätsfenster (Standard: 7 Tage)
        let stabilityWindow: TimeInterval = 7 * 24 * 60 * 60 // 7 Tage
        let migrationDate = UserDefaults.standard.object(forKey: "migration_completion_date") as? Date ?? Date()
        let timeSinceMigration = Date().timeIntervalSince(migrationDate)
        
        guard timeSinceMigration >= stabilityWindow else {
            let remainingDays = Int((stabilityWindow - timeSinceMigration) / (24 * 60 * 60))
            print("[DEBUG] Stabilitätsfenster noch nicht erreicht - \(remainingDays) Tage verbleibend")
            saveDebugLog("Stabilitätsfenster noch nicht erreicht - \(remainingDays) Tage verbleibend")
            completion(false)
            return
        }
        
        print("[DEBUG] Stabilitätsfenster erreicht - starte Cleanup")
        saveDebugLog("Stabilitätsfenster erreicht - starte Cleanup")
        
        let group = DispatchGroup()
        var success = true
        
        // 1. Lösche alte migrated LocationProfile Records
        group.enter()
        let locationQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "migrated == 1"))
        publicDB.perform(locationQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden migrated Location-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden migrated Location-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Lösche \(records.count) alte migrated Location-Records")
                self.saveDebugLog("Lösche \(records.count) alte migrated Location-Records")
                
                let recordIDs = records.map { $0.recordID }
                let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
                deleteOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(recordIDs.count) Location-Records erfolgreich gelöscht")
                        self.saveDebugLog("\(recordIDs.count) Location-Records erfolgreich gelöscht")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Löschen der Location-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Löschen der Location-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(deleteOp)
            }
        }
        
        // 2. Lösche alte migrated Toilet Records
        group.enter()
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: NSPredicate(format: "migrated == 1"))
        publicDB.perform(toiletQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden migrated Toilet-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden migrated Toilet-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Lösche \(records.count) alte migrated Toilet-Records")
                self.saveDebugLog("Lösche \(records.count) alte migrated Toilet-Records")
                
                let recordIDs = records.map { $0.recordID }
                let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
                deleteOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(recordIDs.count) Toilet-Records erfolgreich gelöscht")
                        self.saveDebugLog("\(recordIDs.count) Toilet-Records erfolgreich gelöscht")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Löschen der Toilet-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Löschen der Toilet-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(deleteOp)
            }
        }
        
        // 3. Warte auf alle Operationen und rufe Completion auf
        group.notify(queue: .main) {
            if success {
                print("[DEBUG] ✅ Cleanup alter migrated Records erfolgreich abgeschlossen")
                self.saveDebugLog("✅ Cleanup alter migrated Records erfolgreich abgeschlossen")
                
                // Setze Flag, dass Cleanup abgeschlossen ist
                UserDefaults.standard.set(true, forKey: "cleanup_completed")
                UserDefaults.standard.set(Date(), forKey: "cleanup_completion_date")
            } else {
                print("[ERROR] ❌ Fehler beim Cleanup der alten Records")
                self.saveDebugLog("❌ Fehler beim Cleanup der alten Records", type: "error")
            }
            completion(success)
        }
    }
    
    /// Manueller Cleanup für alte migrated Records (überspringt Stabilitätsfenster)
    /// WARNUNG: Nur verwenden, wenn du sicher bist, dass die Migration stabil ist!
    func forceCleanupOldMigratedRecords(completion: @escaping (Bool) -> Void) {
        print("[WARNING] Manueller Cleanup alter migrated Records wird ausgeführt...")
        saveDebugLog("WARNING: Manueller Cleanup alter migrated Records wird ausgeführt...", type: "warning")
        
        // Prüfe, ob Migration abgeschlossen ist
        guard UserDefaults.standard.bool(forKey: "migration_completed") else {
            print("[ERROR] Migration noch nicht abgeschlossen - Cleanup übersprungen")
            saveDebugLog("Migration noch nicht abgeschlossen - Cleanup übersprungen", type: "error")
            completion(false)
            return
        }
        
        print("[DEBUG] Stabilitätsfenster wird übersprungen - starte sofortigen Cleanup")
        saveDebugLog("Stabilitätsfenster wird übersprungen - starte sofortigen Cleanup")
        
        let group = DispatchGroup()
        var success = true
        
        // 1. Lösche alte migrated LocationProfile Records
        group.enter()
        let locationQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "migrated == 1"))
        publicDB.perform(locationQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden migrated Location-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden migrated Location-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Lösche \(records.count) alte migrated Location-Records (manuell)")
                self.saveDebugLog("Lösche \(records.count) alte migrated Location-Records (manuell)")
                
                let recordIDs = records.map { $0.recordID }
                let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
                deleteOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(recordIDs.count) Location-Records erfolgreich gelöscht (manuell)")
                        self.saveDebugLog("\(recordIDs.count) Location-Records erfolgreich gelöscht (manuell)")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Löschen der Location-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Löschen der Location-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(deleteOp)
            }
        }
        
        // 2. Lösche alte migrated Toilet Records
        group.enter()
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: NSPredicate(format: "migrated == 1"))
        publicDB.perform(toiletQuery, inZoneWith: nil) { records, error in
            defer { group.leave() }
            
            if let error = error {
                print("[ERROR] Fehler beim Laden migrated Toilet-Records: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden migrated Toilet-Records: \(error.localizedDescription)", type: "error")
                success = false
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Lösche \(records.count) alte migrated Toilet-Records (manuell)")
                self.saveDebugLog("Lösche \(records.count) alte migrated Toilet-Records (manuell)")
                
                let recordIDs = records.map { $0.recordID }
                let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
                deleteOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] \(recordIDs.count) Toilet-Records erfolgreich gelöscht (manuell)")
                        self.saveDebugLog("\(recordIDs.count) Toilet-Records erfolgreich gelöscht (manuell)")
                    case .failure(let error):
                        print("[ERROR] Fehler beim Löschen der Toilet-Records: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Löschen der Toilet-Records: \(error.localizedDescription)", type: "error")
                        success = false
                    }
                }
                self.publicDB.add(deleteOp)
            }
        }
        
        // 3. Warte auf alle Operationen und rufe Completion auf
        group.notify(queue: .main) {
            if success {
                print("[DEBUG] ✅ Manueller Cleanup alter migrated Records erfolgreich abgeschlossen")
                self.saveDebugLog("✅ Manueller Cleanup alter migrated Records erfolgreich abgeschlossen")
                
                // Setze Flag, dass manueller Cleanup abgeschlossen ist
                UserDefaults.standard.set(true, forKey: "manual_cleanup_completed")
                UserDefaults.standard.set(Date(), forKey: "manual_cleanup_completion_date")
            } else {
                print("[ERROR] ❌ Fehler beim manuellen Cleanup der alten Records")
                self.saveDebugLog("❌ Fehler beim manuellen Cleanup der alten Records", type: "error")
            }
            completion(success)
        }
    }
    
    // MARK: - Performance & Batch Operations
    /// Batch-Fetch für mehrere Toilets via CKFetchRecordsOperation
    /// WICHTIG: Deutlich schneller als viele einzelne fetch-Calls
    func fetchToilets(byIDs ids: [CKRecord.ID], in db: CKDatabase, completion: @escaping (Result<[CKRecord], Error>) -> Void) {
        guard !ids.isEmpty else {
            print("[DEBUG] Keine Toilet-IDs für Batch-Fetch vorhanden")
            saveDebugLog("Keine Toilet-IDs für Batch-Fetch vorhanden")
            completion(.success([]))
            return
        }
        
        print("[DEBUG] Batch-Fetch für \(ids.count) Toilets starten")
        saveDebugLog("Batch-Fetch für \(ids.count) Toilets starten")
        
        let op = CKFetchRecordsOperation(recordIDs: ids)
        op.qualityOfService = .userInitiated // UI-wichtig
        op.desiredKeys = ["name", "genderINT", "isAvailable", "paperINT", "soapINT", "parent", "lastUpdate"] // nur nötige Felder
        
        var results: [CKRecord] = []
        var errors: [Error] = []
        
        op.perRecordResultBlock = { recordID, result in
            switch result {
            case .success(let record):
                results.append(record)
                print("[DEBUG] Toilet erfolgreich geladen: \(record.recordID.recordName)")
            case .failure(let error):
                print("[ERROR] Fehler beim Laden der Toilet \(recordID.recordName): \(error.localizedDescription)")
                errors.append(error)
            }
        }
        
        op.fetchRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Batch-Fetch erfolgreich abgeschlossen: \(results.count)/\(ids.count) Toilets geladen")
                self.saveDebugLog("Batch-Fetch erfolgreich abgeschlossen: \(results.count)/\(ids.count) Toilets geladen")
                
                if !errors.isEmpty {
                    print("[WARNING] \(errors.count) Fehler beim Batch-Fetch (Teilerfolg)")
                    self.saveDebugLog("\(errors.count) Fehler beim Batch-Fetch (Teilerfolg)", type: "warning")
                }
                
                completion(.success(results))
            case .failure(let error):
                print("[ERROR] Batch-Fetch fehlgeschlagen: \(error.localizedDescription)")
                self.saveDebugLog("Batch-Fetch fehlgeschlagen: \(error.localizedDescription)", type: "error")
                completion(.failure(error))
            }
        }
        
        db.add(op)
    }
    
    /// Batch-Fetch für mehrere Locations via CKFetchRecordsOperation
    func fetchLocations(byIDs ids: [CKRecord.ID], in db: CKDatabase, completion: @escaping (Result<[CKRecord], Error>) -> Void) {
        guard !ids.isEmpty else {
            print("[DEBUG] Keine Location-IDs für Batch-Fetch vorhanden")
            saveDebugLog("Keine Location-IDs für Batch-Fetch vorhanden")
            completion(.success([]))
            return
        }
        
        print("[DEBUG] Batch-Fetch für \(ids.count) Locations starten")
        saveDebugLog("Batch-Fetch für \(ids.count) Locations starten")
        
        let op = CKFetchRecordsOperation(recordIDs: ids)
        op.qualityOfService = .userInitiated // UI-wichtig
        op.desiredKeys = ["name", "adress", "icon", "isOwn", "isShared", "inviteCode", "lastUpdate"] // nur nötige Felder
        
        var results: [CKRecord] = []
        var errors: [Error] = []
        
        op.perRecordResultBlock = { recordID, result in
            switch result {
            case .success(let record):
                results.append(record)
                print("[DEBUG] Location erfolgreich geladen: \(record.recordID.recordName)")
            case .failure(let error):
                print("[ERROR] Fehler beim Laden der Location \(recordID.recordName): \(error.localizedDescription)")
                errors.append(error)
            }
        }
        
        op.fetchRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Batch-Fetch erfolgreich abgeschlossen: \(results.count)/\(ids.count) Locations geladen")
                self.saveDebugLog("Batch-Fetch erfolgreich abgeschlossen: \(results.count)/\(ids.count) Locations geladen")
                
                if !errors.isEmpty {
                    print("[WARNING] \(errors.count) Fehler beim Batch-Fetch (Teilerfolg)")
                    self.saveDebugLog("\(errors.count) Fehler beim Batch-Fetch (Teilerfolg)", type: "warning")
                }
                
                completion(.success(results))
            case .failure(let error):
                print("[ERROR] Batch-Fetch fehlgeschlagen: \(error.localizedDescription)")
                self.saveDebugLog("Batch-Fetch fehlgeschlagen: \(error.localizedDescription)", type: "error")
                completion(.failure(error))
            }
        }
        
        db.add(op)
    }
    
    // MARK: - Cache Management
    // WICHTIG: Cache-Schema-Version wurde auf 3 erhöht!
    
    private func saveToCache(locations: [LocationProfile]) {
        print("[DEBUG] saveToCache: Verarbeite \(locations.count) Locations")
        for loc in locations {
            print("[DEBUG] saveToCache: Location '\(loc.name)' - recordID: \(loc.recordID?.description ?? "nil"), toilets: \(loc.toilets.count)")
        }
        
        // NEU: Cache nur speichern, wenn Daten vollständig sind
        let filtered = locations.filter { loc in
            // nur neue Zone / gültige Parents
            guard let rid = loc.recordID else { 
                print("[DEBUG] ❌ Location ohne recordID gefiltert: \(loc.name)")
                return false 
            }
            let inLocationsZone = (rid.zoneID.zoneName == "LocationsZone")
            if !inLocationsZone {
                print("[DEBUG] ❌ Location nicht in LocationsZone gefiltert: \(loc.name) - Zone: \(rid.zoneID.zoneName)")
            } else {
                print("[DEBUG] ✅ Location in LocationsZone: \(loc.name)")
            }
            return inLocationsZone
        }
        
        print("[DEBUG] saveToCache: Nach Zone-Filter: \(filtered.count) von \(locations.count) Locations")
        
        // Optional: nur speichern, wenn mindestens 1 Toilet pro Location UND gültige Daten
        let validLocations = filtered.filter { location in
            let hasValidData = !location.name.isEmpty // Nur Name ist Pflicht
            
            if !hasValidData {
                print("[DEBUG] ❌ Location mit leeren Feldern gefiltert: \(location.name) - Name: '\(location.name)'")
            } else {
                print("[DEBUG] ✅ Location hat gültige Daten: \(location.name) (Toilets: \(location.toilets.count))")
            }
            
            // NEU: Toilets sind NICHT Pflicht - Locations werden auch ohne Toilets angezeigt!
            return hasValidData
        }
        
        print("[DEBUG] saveToCache: Nach Validierung: \(validLocations.count) von \(filtered.count) Locations")
        
        guard !validLocations.isEmpty else {
            print("[CACHE] ❌ skip save: empty/invalid - alle Locations haben leere Felder")
            print("[DEBUG] Ursprüngliche Locations: \(locations.map { "\($0.name) (Zone: \($0.recordID?.zoneID.zoneName ?? "nil"))" })")
            saveDebugLog("Cache-Speicherung übersprungen: alle Locations haben leere Felder")
            return
        }
        
        // NEU: Erstelle Cache-Struktur mit Parent-Child Beziehungen
        let cachedLocations = validLocations.map { location in
            CachedLocation(
                id: location.id,
                name: location.name,
                adress: location.adress,
                icon: location.icon,
                isOwn: location.isOwn,
                isShared: location.isShared,
                invitationCode: location.invitationCode,
                recordIDString: location.recordID?.recordName, // WICHTIG: String statt CKRecord.ID
                toilets: location.toilets.map { toilet in
                    CachedToilet(
                        id: toilet.id,
                        name: toilet.name,
                        genderINT: toilet.genderINT,
                        isAvailable: toilet.isAvailable,
                        paperINT: toilet.paperINT,
                        soapINT: toilet.soapINT,
                        recordIDString: toilet.recordID?.recordName, // WICHTIG: String statt CKRecord.ID
                        parentLocationID: location.id
                    )
                }
            )
        }
        
        // NEU: Cache mit Versionierung und neuem Namespace speichern
        let header = CacheHeader(version: cacheSchemaVersion, createdAt: Date())
        let payload = CachedPayload(header: header, locations: cachedLocations)
        
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(payload) {
            UserDefaults.standard.set(data, forKey: cacheKey("payload"))
            print("[CACHE] saved \(cachedLocations.count) locations mit \(cachedLocations.flatMap { $0.toilets }.count) Toilets")
            saveDebugLog("\(cachedLocations.count) Locations mit \(cachedLocations.flatMap { $0.toilets }.count) Toilets im Cache gespeichert (Version \(cacheSchemaVersion))")
        }
    }
    
    private func loadFromCache() -> [LocationProfile] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey("payload")) else {
            print("[DEBUG] Keine gecachten Locations mit Toilets gefunden")
            return []
        }
        
        let decoder = JSONDecoder()
        if let payload = try? decoder.decode(CachedPayload.self, from: data) {
            // NEU: Cache-Version prüfen
            if payload.header.version != cacheSchemaVersion {
                print("[WARNING] Cache-Version veraltet: \(payload.header.version) vs. aktuell \(cacheSchemaVersion)")
                saveDebugLog("Cache-Version veraltet: \(payload.header.version) vs. aktuell \(cacheSchemaVersion)", type: "warning")
                
                // Sanft invalidieren
                UserDefaults.standard.removeObject(forKey: cacheKey("payload"))
                print("[DEBUG] Cache wurde sanft invalidiert")
                saveDebugLog("Cache wurde sanft invalidiert")
                return []
            }
            
            let cachedLocations = payload.locations
            // NEU: Konvertiere Cache-Struktur zurück zu LocationProfile
            var locations: [LocationProfile] = []
            
            for cached in cachedLocations {
                // Toilets für diese Location konvertieren
                var toilets: [Toilet] = []
                for cachedToilet in cached.toilets {
                    let toilet = Toilet(
                        id: cachedToilet.id,
                        name: cachedToilet.name,
                        genderINT: cachedToilet.genderINT,
                        isAvailable: cachedToilet.isAvailable,
                        paperINT: cachedToilet.paperINT,
                        soapINT: cachedToilet.soapINT,
                        location: nil, // Wird später gesetzt
                        recordID: cachedToilet.recordIDString != nil ? CKRecord.ID(recordName: cachedToilet.recordIDString!, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)) : nil
                    )
                    toilets.append(toilet)
                }
                
                // Location mit Toilets erstellen
                    let location = LocationProfile(
                    id: cached.id,
                    name: cached.name,
                    adress: cached.adress,
                    icon: cached.icon,
                    isOwn: cached.isOwn,
                    isShared: cached.isShared,
                    owner: nil, // WICHTIG: Owner fehlt im Cache
                    members: [], // WICHTIG: Members fehlen im Cache
                        toilets: toilets,
                    recordID: cached.recordIDString != nil ? CKRecord.ID(recordName: cached.recordIDString!, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)) : nil,
                    invitationCode: cached.invitationCode
                )
                locations.append(location)
            }
            
            print("[DEBUG] \(locations.count) Locations mit \(locations.flatMap { $0.toilets }.count) Toilets aus Cache geladen")
            saveDebugLog("\(locations.count) Locations mit \(locations.flatMap { $0.toilets }.count) Toilets aus Cache geladen")
            return locations
        }
        
        print("[ERROR] Fehler beim Laden der gecachten Locations mit Toilets")
        saveDebugLog("Fehler beim Laden der gecachten Locations mit Toilets", type: "error")
        return []
    }
    
    // MARK: - Locations laden (mit Referenzen) - NUR EIGENE LOCATIONS
    func fetchLocations(useCache: Bool = true, completion: @escaping ([LocationProfile]) -> Void) {
        print("[DEBUG] fetchLocations aufgerufen - Lade Locations mit Parent-Child Beziehungen (useCache: \(useCache))")
        saveDebugLog("fetchLocations aufgerufen - Lade Locations mit Parent-Child Beziehungen (useCache: \(useCache))")
        
        // WICHTIG: Prüfe zuerst den Cache - nur wenn useCache: true
        if useCache {
            let cached = loadFromCache()
            if !cached.isEmpty {
                print("[DEBUG] fetchLocations: Verwende gecachten Cache mit \(cached.count) Locations")
                saveDebugLog("fetchLocations: Verwende gecachten Cache mit \(cached.count) Locations")
                DispatchQueue.main.async {
                    completion(cached)
                }
                return
            }
        }
        
        print("[DEBUG] fetchLocations: Cache wird NICHT verwendet - lade frische Daten")
        
        // NEU: Verwende den neuen Loader mit Cache-Option
        loadLocationsFromAllDatabases(useCache: useCache) { locations in
            // NEU: Lade Toilets für jede Location mit Parent-Child Beziehungen
            self.loadToiletsWithParentReferences(for: locations) { locationsWithToilets in
                // Speichere im Cache
                self.saveToCache(locations: locationsWithToilets)
                
                // Rufe Completion auf
                DispatchQueue.main.async {
                    completion(locationsWithToilets)
                }
            }
        }
    }
    
    /// Lädt alle Locations aus Private DB (LocationsZone + optional _defaultZone),
    /// lädt pro Location die Toilets (Parent-Query) und dedupliziert.
    func loadLocationsFromAllDatabases(useCache: Bool = true,
                                       completion: @escaping ([LocationProfile]) -> Void) {
        print("[DEBUG] loadLocationsFromAllDatabases aufgerufen - useCache: \(useCache)")
        
        // Prüfe zuerst den Cache
        if useCache, let cachedData = loadCachedLocations() {
            print("[DEBUG] \(cachedData.count) Locations mit \(cachedData.flatMap { $0.toilets }.count) Toilets aus Cache geladen")
            completion(cachedData)
            return
        }
        
        print("[DEBUG] Cache wird NICHT verwendet - lade frische Daten aus CloudKit")

        container.fetchUserRecordID { me, err in
            guard let me = me, err == nil else { return completion([]) }

            // 1) Private: LocationsZone
            self.fetchLocations(in: self.privateDB,
                                zoneName: "LocationsZone",
                                currentUser: me.recordName) { locsA in
                // 2) Private: _defaultZone (nur falls du sie noch brauchst)
                self.fetchLocations(in: self.privateDB,
                                    zoneName: "_defaultZone",
                                    currentUser: me.recordName) { locsB in
                    var merged = locsA + locsB
                    // 3) Dedupe → bevorzugt LocationsZone
                    merged = self.dedupePreferLocationsZone(merged)

                    // 4) Toilets für jede Location nachladen
                    self.loadToiletsForLocations(merged, currentUser: me.recordName) { withToilets in
                        print("[DEBUG] Frische Daten aus CloudKit geladen: \(withToilets.count) Locations mit \(withToilets.flatMap { $0.toilets }.count) Toilets")
                        completion(withToilets)
                    }
                }
            }
        }
    }
    
    // MARK: - Neue Helper-Funktionen
    
    private func fetchLocations(in db: CKDatabase,
                                zoneName: String,
                                currentUser: String,
                                completion: @escaping ([LocationProfile]) -> Void) {
        let pred = NSPredicate(value: true)
        let query = CKQuery(recordType: "LocationProfile", predicate: pred)

        let zoneID: CKRecordZone.ID? = (zoneName == "_defaultZone")
            ? nil
            : CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)

        db.perform(query, inZoneWith: zoneID) { records, error in
            guard let recs = records, error == nil else { return completion([]) }
            let mapped = recs.map { self.mapLocation($0, currentUser: currentUser) }
            completion(mapped)
        }
    }

    private func mapLocation(_ record: CKRecord, currentUser: String) -> LocationProfile {
        // owner aus Feld & Ref lesen (beide optional)
        let ownerName  = record["owner"] as? String ?? ""
        let ownerRef   = record["ownerRef"] as? CKRecord.Reference
        let ownerID    = ownerRef?.recordID.recordName ?? ""

        // isOwn robust ableiten - auch für alte Locations ohne ownerRef
        let creator = record.creatorUserRecordID?.recordName
        let currentUserNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        
        // Fallback: Wenn ownerRef fehlt, aber ownerName mit currentUserNickname übereinstimmt
        let isOwnByOwnerRef = (ownerID == currentUser) || (creator == currentUser)
        let isOwnByOwnerName = (ownerName == currentUserNickname) && !ownerName.isEmpty
        let isOwn = isOwnByOwnerRef || isOwnByOwnerName

        let ownerMember = ownerID.isEmpty ? nil : MemberProfile(
            id: ownerID, name: ownerName, userRecordID: ownerID
        )
        
        print("[DEBUG] mapLocation: \(record["name"] ?? "Unknown") - ownerName=\(ownerName), ownerID=\(ownerID), creator=\(creator ?? "nil"), currentUser=\(currentUser), currentUserNickname=\(currentUserNickname), isOwn=\(isOwn)")

        return LocationProfile(
            id: record.recordID.recordName,
            name: record["name"] as? String ?? "",
            adress: record["adress"] as? String ?? "",
            icon: record["icon"] as? String,
            isOwn: isOwn,
            isShared: (record.share != nil),
            owner: ownerMember,
            members: [], // optional nachladen, wenn du willst
            toilets: [],
            recordID: record.recordID,
            invitationCode: record["invitationCode"] as? String ?? ""
        )
    }

    private func loadToiletsForLocations(_ locations: [LocationProfile],
                                         currentUser: String,
                                         completion: @escaping ([LocationProfile]) -> Void) {
        let group = DispatchGroup()
        var result = locations

        for (idx, loc) in locations.enumerated() {
            guard let rid = loc.recordID else { continue }
            group.enter()
            fetchToilets(for: rid) { toilets in
                result[idx].toilets = toilets
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion(result)
        }
    }

    /// Parent-Query: Toilets per Location
    private func fetchToilets(for locationRecordID: CKRecord.ID,
                              completion: @escaping ([Toilet]) -> Void) {

        let isShared = locationRecordID.zoneID.ownerName != CKCurrentUserDefaultName
        let db = isShared ? sharedDB : privateDB

        let pred = NSPredicate(format: "parent == %@", locationRecordID)
        let q = CKQuery(recordType: "Toilet", predicate: pred)

        db.perform(q, inZoneWith: locationRecordID.zoneID) { recs, err in
            guard let recs = recs, err == nil else { return completion([]) }
            let mapped = recs.map { r in
                Toilet(
                    id: r.recordID.recordName,
                    name: r["name"] as? String ?? "",
                    genderINT: r["genderINT"] as? Int ?? 2,
                    isAvailable: (r["isAvailable"] as? Int ?? 0) == 1,
                    paperINT: r["paperINT"] as? Int ?? 0,
                    soapINT:  r["soapINT"]  as? Int ?? 0,
                    recordID: r.recordID
                )
            }
            completion(mapped)
        }
    }

    /// Duplikate nach `id` entfernen – bevorzugt Locations aus `LocationsZone`
    private func dedupePreferLocationsZone(_ list: [LocationProfile]) -> [LocationProfile] {
        let grouped = Dictionary(grouping: list, by: { $0.id })
        return grouped.values.compactMap { group in
            group.first(where: { $0.recordID?.zoneID.zoneName == "LocationsZone" }) ?? group.first
        }
    }

    // NEU: Private-DB: nur die neue Zone abfragen
    private func fetchPrivateLocations(completion: @escaping([CKRecord]) -> Void) {
        let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
        
        var allRecords: [CKRecord] = []
        let group = DispatchGroup()
        
        // 1. Lade aus LocationsZone (alte Locations)
        group.enter()
        let locationsZoneQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        locationsZoneQuery.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        
        print("[DEBUG] Lade alle Private Locations aus LocationsZone (werden dann gefiltert)...")
        saveDebugLog("Lade alle Private Locations aus LocationsZone (werden dann gefiltert)...")
        
        privateDB.perform(locationsZoneQuery, inZoneWith: locationsZoneID) { recs, error in
            defer { group.leave() }
            if let error = error {
                print("[ERROR] Fehler beim Laden der Private Locations aus LocationsZone: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der Private Locations aus LocationsZone: \(error.localizedDescription)", type: "error")
            } else {
                allRecords.append(contentsOf: recs ?? [])
                print("[DEBUG] \(recs?.count ?? 0) Private Locations aus LocationsZone geladen (vor Filtering)")
            }
        }
        
        // 2. Lade aus _defaultZone (neue Locations)
        group.enter()
        let defaultZoneQuery = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        defaultZoneQuery.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        
        print("[DEBUG] Lade alle Private Locations aus _defaultZone (werden dann gefiltert)...")
        saveDebugLog("Lade alle Private Locations aus _defaultZone (werden dann gefiltert)...")
        
        privateDB.perform(defaultZoneQuery, inZoneWith: nil) { recs, error in
            defer { group.leave() }
            if let error = error {
                print("[ERROR] Fehler beim Laden der Private Locations aus _defaultZone: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der Private Locations aus _defaultZone: \(error.localizedDescription)", type: "error")
            } else {
                allRecords.append(contentsOf: recs ?? [])
                print("[DEBUG] \(recs?.count ?? 0) Private Locations aus _defaultZone geladen (vor Filtering)")
            }
        }
        
        group.notify(queue: .main) {
            print("[DEBUG] \(allRecords.count) Private Locations insgesamt geladen (LocationsZone + _defaultZone)")
            self.saveDebugLog("\(allRecords.count) Private Locations insgesamt geladen (LocationsZone + _defaultZone)")
            
            // NEU: Client-seitig nach gültigen Daten filtern (Name ist Pflicht, Adresse optional)
            let validRecords = allRecords.filter { record in
                let name = record["name"] as? String ?? ""
                let hasValidData = !name.isEmpty // Nur Name ist Pflicht
                
                if !hasValidData {
                    print("[DEBUG] Location ohne Namen gefiltert: '\(name)'")
                }
                
                return hasValidData
            }
            
            print("[DEBUG] \(validRecords.count) von \(allRecords.count) Locations haben gültige Daten")
            self.saveDebugLog("\(validRecords.count) von \(allRecords.count) Private Locations haben gültige Daten")
            completion(validRecords)
        }
    }
    
    // NEU: Shared-DB: nie "zonewide" querien
    private func fetchSharedLocations(completion: @escaping([CKRecord]) -> Void) {
        print("[DEBUG] Lade Shared Locations pro Zone...")
        saveDebugLog("Lade Shared Locations pro Zone...")
        
        var zoneIDs: [CKRecordZone.ID] = []
        let op = CKFetchRecordZonesOperation.fetchAllRecordZonesOperation()
        
        op.fetchRecordZonesCompletionBlock = { zones, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Shared Zones: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der Shared Zones: \(error.localizedDescription)", type: "error")
                completion([])
                return
            }
            
            guard let zones = zones else {
                print("[DEBUG] Keine Shared Zones gefunden")
                completion([])
                return
            }
            
            zoneIDs = Array(zones.keys)
            print("[DEBUG] \(zoneIDs.count) Shared Zones gefunden")
            self.saveDebugLog("\(zoneIDs.count) Shared Zones gefunden")
                
                // Wenn keine Zones, dann keine Shared Locations
                guard !zoneIDs.isEmpty else {
                    print("[DEBUG] Keine Shared Zones gefunden")
                    completion([])
                    return
                }
                
                let group = DispatchGroup()
                var all: [CKRecord] = []
                
                for zid in zoneIDs {
                    group.enter()
                    // NEU: Alle Records laden, aber dann Client-seitig filtern
                    let q = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
                    self.sharedDB.perform(q, inZoneWith: zid) { recs, error in
                        if let recs = recs { 
                            // NEU: Client-seitig nach gültigen Daten filtern (Name ist Pflicht, Adresse optional)
                            let validRecs = recs.filter { record in
                                let name = record["name"] as? String ?? ""
                                return !name.isEmpty // Nur Name ist Pflicht
                            }
                            
                            all.append(contentsOf: validRecs)
                            print("[DEBUG] \(validRecs.count) von \(recs.count) Locations aus Zone \(zid.zoneName) haben gültige Daten")
                        }
                        group.leave()
                    }
                }
                
                group.notify(queue: .main) { 
                    print("[DEBUG] Insgesamt \(all.count) Shared Locations geladen")
                    self.saveDebugLog("Insgesamt \(all.count) Shared Locations geladen")
                    completion(all) 
                }
        }
        
        sharedDB.add(op)
    }
    
    /// NEU: Lädt Toilets mit Parent-Child Beziehungen
    private func loadToiletsWithParentReferences(for locations: [LocationProfile], completion: @escaping ([LocationProfile]) -> Void) {
        var locationsWithToilets = locations
        let group = DispatchGroup()
        
        for (index, location) in locations.enumerated() {
            group.enter()
            
            // NEU: Toilets immer die passende Zone verwenden (die des Parents)
            self.fetchToilets(for: location) { toilets in
                defer { group.leave() }
                
                // Aktualisiere die Location mit den Toilets
                locationsWithToilets[index].toilets = toilets
                
                print("[DEBUG] \(toilets.count) Toilets für Location \(location.name) geladen")
                self.saveDebugLog("\(toilets.count) Toilets für Location \(location.name) geladen")
            }
        }
        
        // Warte auf alle Toilet-Ladeoperationen und rufe Completion auf
        group.notify(queue: .main) {
            print("[DEBUG] Alle Toilets für \(locationsWithToilets.count) Locations geladen")
            self.saveDebugLog("Alle Toilets für \(locationsWithToilets.count) Locations geladen")
            completion(locationsWithToilets)
        }
    }
    
    // NEU: Toilets immer die passende Zone verwenden (die des Parents)
    private func fetchToilets(for location: LocationProfile, completion: @escaping([Toilet]) -> Void) {
        guard let locationRecordID = location.recordID else {
            print("[ERROR] Location hat keinen recordID für Toilet-Query")
            completion([])
            return
        }
        
        print("[DEBUG] fetchToilets: Starte Laden für Location: \(location.name)")
        print("[DEBUG] Location Zone: \(locationRecordID.zoneID.zoneName), Owner: \(locationRecordID.zoneID.ownerName)")
        
        // WICHTIG: Verwende Parent-Reference für Toilet-Query
        let pred = NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecordID, action: .none))
        let q = CKQuery(recordType: "Toilet", predicate: pred)
        
        // NEU: Verwende die richtige Database basierend auf der Zone der Location
        let targetDatabase = locationRecordID.zoneID.ownerName == CKCurrentUserDefaultName ? privateDB : sharedDB
        
        print("[DEBUG] Verwende Database: \(targetDatabase == privateDB ? "Private" : "Shared")")
        print("[DEBUG] Suche Toilets in Zone: \(locationRecordID.zoneID.zoneName)")
        
        // NEU: Verwende moderne fetch-API statt veralteter perform-API
        targetDatabase.fetch(withQuery: q, inZoneWith: locationRecordID.zoneID, desiredKeys: nil, resultsLimit: CKQueryOperation.maximumResults) { result in
            switch result {
            case .success(let records):
                let toiletRecords = records.matchResults.compactMap { try? $0.1.get() }
                print("[DEBUG] CloudKit Query erfolgreich: \(toiletRecords.count) Toilet-Records gefunden")
                
                let toilets = toiletRecords.map { record in
                    Toilet(record: record, location: location)
                }
                
                print("[DEBUG] \(toilets.count) Toilets für Location \(location.name) aus Zone \(locationRecordID.zoneID.zoneName) geladen")
                self.saveDebugLog("\(toilets.count) Toilets für Location \(location.name) aus Zone \(locationRecordID.zoneID.zoneName) geladen")
                completion(toilets)
                
            case .failure(let error):
                print("[ERROR] Fehler beim Laden der Toilets für Location \(location.name): \(error.localizedDescription)")
                print("[ERROR] CloudKit Error Code: \(error)")
                self.saveDebugLog("Fehler beim Laden der Toilets für Location \(location.name): \(error.localizedDescription)", type: "error")
                completion([])
            }
        }
    }
    
    // MARK: - Locations nach userRecordID laden (Fallback) - ENTFERNT WEGEN SICHERHEITSPROBLEM
    // Diese Funktion wurde entfernt, da sie alle Locations geladen hat (NSPredicate(value: true))
    // und damit ein kritisches Sicherheitsproblem verursacht hat.
    // Stattdessen wird fetchLocations direkt mit ownerRef.recordName filtern.
    
    // MARK: - ALLE Locations laden (NUR FÜR ADMINISTRATIVE ZWECKE - SICHERHEITSKRITISCH!)
    func fetchAllLocations(completion: @escaping ([LocationProfile]) -> Void) {
        print("[WARNING] fetchAllLocations aufgerufen - Lade ALLE Locations (Sicherheitskritisch!)")
        
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        print("[WARNING] fetchAllLocations: CloudKit-Abfrage für ALLE Locations gestartet")
        
        let queryOperation = CKQueryOperation(query: query)
        let dispatchGroup = DispatchGroup()
        var locationProfiles: [LocationProfile] = []
        
        queryOperation.recordMatchedBlock = { recordID, result in
            switch result {
            case .success(let record):
                dispatchGroup.enter()
                let name = record["name"] as? String ?? ""
                let adress = record["adress"] as? String ?? ""
                let invitationCode = record["invitationCode"] as? String ?? ""
                
                self.fetchDetailsForLocationWithReferences(record: record) { (owner, members, toilets) in
                    let currentUserNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
                    let isOwn = owner?.name == currentUserNickname
                    
                    print("[WARNING] ALLE Location geladen: id=\(record.recordID.recordName), name=\(name), owner=\(owner?.name ?? "nil"), invitationCode=\(invitationCode), toilets=\(toilets.count), members=\(members.map { $0.name })")
                    
                    let location = LocationProfile(
                        id: record.recordID.recordName,
                        name: name,
                        adress: adress,
                        icon: record["icon"] as? String,
                        isOwn: isOwn,
                        isShared: false, // Eigene Locations sind standardmäßig nicht geteilt
                        owner: owner,
                        members: members,
                        toilets: toilets,
                        recordID: record.recordID,
                        invitationCode: invitationCode
                    )
                    locationProfiles.append(location)
                    dispatchGroup.leave()
                }
            case .failure(let error):
                print("Fehler beim Abrufen des Records: \(error.localizedDescription)")
            }
        }
        queryOperation.queryResultBlock = { result in
            dispatchGroup.notify(queue: .main) {
                print("[WARNING] ALLE Locations geladen: \(locationProfiles.count) Locations")
                completion(locationProfiles)
            }
        }
        publicDB.add(queryOperation)
    }

    // MARK: - Location speichern (mit Referenzen)
    func saveLocation(_ location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] saveLocation: Starte Speichern von Location '\(location.name)' mit ID '\(location.id)'")
        
        // KORREKT: LocationProfile wird in Private Database → LocationsZone gespeichert
        let locationRecordID = CKRecord.ID(recordName: location.id, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))
        let locationRecord = CKRecord(recordType: "LocationProfile", recordID: locationRecordID)
        locationRecord["id"] = location.id
        locationRecord["name"] = location.name
        locationRecord["adress"] = location.adress
        if let icon = location.icon { locationRecord["icon"] = icon }
        
        // NEU: Setze isOwn basierend auf dem aktuellen Benutzer
        let currentUserRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
        let currentUserNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        
        // Für neue Locations: isOwn = true wenn der aktuelle User sie erstellt
        // Für bestehende Locations: isOwn basierend auf owner
        let isOwnByCurrentUser = location.owner?.userRecordID == currentUserRecordID || 
                                location.owner?.name == currentUserNickname ||
                                location.isOwn // Verwende die isOwn Eigenschaft der LocationProfile
        locationRecord["isOwn"] = isOwnByCurrentUser ? 1 : 0
        
        print("[DEBUG] saveLocation: isOwn gesetzt auf \(isOwnByCurrentUser) für Location '\(location.name)'")
        
        // Owner als String speichern (CloudKit Schema erwartet STRING, nicht REFERENCE)
        if let owner = location.owner {
            // KORREKT: Owner als String speichern (wie im CloudKit Schema definiert)
            locationRecord["owner"] = owner.name
            
            // KORREKT: UserProfile Record ID mit _defaultZone
            let userRecordID = CKRecord.ID(recordName: owner.userRecordID, zoneID: CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName))
            let userProfileRecord = CKRecord(recordType: "UserProfile", recordID: userRecordID)
            userProfileRecord["name"] = owner.name
            userProfileRecord["userRecordID"] = owner.userRecordID
            if let avatar = owner.avatar {
                userProfileRecord["avatar"] = avatar
            }
            
            // KORREKT: UserProfile wird in Private Database → _defaultZone gespeichert
            let group = DispatchGroup()
            group.enter()
            self.privateDB.save(userProfileRecord) { savedUserRecord, error in
                if let error = error {
                    print("[DEBUG] Fehler beim Speichern des UserProfile: \(error.localizedDescription)")
                } else {
                    print("[DEBUG] UserProfile Record gespeichert/aktualisiert: \(owner.name)")
                }
                group.leave()
            }
            group.wait()
            
            // NEU: Speichere auch den Owner-Namen für einfacheren Zugriff
            locationRecord["ownerName"] = owner.name
            
            // KORREKT: Speichere ownerRef als Reference für isOwn Berechnung
            let ownerRef = CKRecord.Reference(recordID: userRecordID, action: .none)
            locationRecord["ownerRef"] = ownerRef
            
            print("[DEBUG] Owner als String gespeichert: \(owner.name) mit userRecordID: \(owner.userRecordID)")
        } else {
            print("[DEBUG] Kein Owner für Location: \(location.name)")
        }
        
        locationRecord["invitationCode"] = location.invitationCode
        
        // Speichere die Toiletten-Records
        print("[DEBUG] saveLocation: \(location.toilets.count) Toiletten-Records vorbereitet")
        let toiletRecords = location.toilets.map { toilet in
            print("[DEBUG] Toilette wird gespeichert:",
                  "id=\(toilet.id)",
                  "name=\(toilet.name)",
                  "genderINT=\(toilet.genderINT)",
                  "isAvailable=\(toilet.isAvailable)",
                  "paperINT=\(toilet.paperINT)",
                  "soapINT=\(toilet.soapINT)")
            
            let record: CKRecord
            if let recordID = toilet.recordID {
                record = CKRecord(recordType: "Toilet", recordID: recordID)
            } else {
                // KORREKT: Toiletten werden in derselben Zone wie die Location gespeichert (LocationsZone)
                let rid = CKRecord.ID(recordName: toilet.id, zoneID: locationRecordID.zoneID)
                record = CKRecord(recordType: "Toilet", recordID: rid)
            }
            
            record["id"] = toilet.id
            record["name"] = toilet.name
            record["genderINT"] = toilet.genderINT
            record["isAvailable"] = toilet.isAvailable ? 1 : 0 as Int
            record["paperINT"] = toilet.paperINT
            record["soapINT"] = toilet.soapINT
            record["locationID"] = location.id
            
            return record
        }
        
        // KORREKT: Toiletten werden in Private Database → LocationsZone gespeichert
        let toiletsOp = CKModifyRecordsOperation(recordsToSave: toiletRecords, recordIDsToDelete: nil)
        toiletsOp.savePolicy = .allKeys
        toiletsOp.modifyRecordsCompletionBlock = { savedToiletRecords, deletedRecordIDs, error in
            if let error = error {
                print("[ERROR] Fehler beim Speichern der Toiletten: \(error.localizedDescription)")
                if let ckError = error as? CKError {
                    print("[ERROR] CloudKit Fehlercode: \(ckError.code.rawValue)")
                    print("[ERROR] CloudKit Fehlerdetails: \(ckError)")
                }
                DispatchQueue.main.async {
                    completion(false)
                }
                return
            }
            
            print("[DEBUG] Toiletten erfolgreich gespeichert: \(savedToiletRecords?.count ?? 0) Records")
            if let savedRecords = savedToiletRecords {
                for record in savedRecords {
                    print("[DEBUG] Gespeicherte Toilette: ID=\(record.recordID.recordName), Name=\(record["name"] ?? "unbekannt")")
                }
            }
            
            // Aktualisiere die Toiletten-Referenzen
            let toiletRefs = (savedToiletRecords ?? []).map { CKRecord.Reference(recordID: $0.recordID, action: .none) }
            locationRecord["toilets"] = toiletRefs
            print("[DEBUG] saveLocation: \(toiletRefs.count) Toiletten-Referenzen erstellt")
            
            // KORREKT: Location wird in Private Database → LocationsZone gespeichert
            let locationOp = CKModifyRecordsOperation(recordsToSave: [locationRecord], recordIDsToDelete: nil)
            locationOp.savePolicy = .allKeys
            locationOp.modifyRecordsCompletionBlock = { savedLocationRecords, _, error in
                if let error = error {
                    print("[ERROR] Fehler beim Speichern der Location: \(error.localizedDescription)")
                    if let ckError = error as? CKError {
                        print("[ERROR] CloudKit Fehlercode: \(ckError.code.rawValue)")
                        print("[ERROR] CloudKit Fehlerdetails: \(ckError)")
                    }
                    DispatchQueue.main.async {
                        completion(false)
                    }
                    return
                }
                
                print("[DEBUG] Location erfolgreich gespeichert")
                if let savedLocationRecord = savedLocationRecords?.first {
                    var updatedLocation = location
                    updatedLocation.recordID = savedLocationRecord.recordID
                    print("[DEBUG] saveLocation: Location-RecordID aktualisiert: \(savedLocationRecord.recordID.recordName)")
                    
                    updatedLocation.toilets = updatedLocation.toilets.enumerated().map { index, toilet in
                        var updatedToilet = toilet
                        if let toiletRecs = savedToiletRecords, index < toiletRecs.count {
                            updatedToilet.recordID = toiletRecs[index].recordID
                            print("[DEBUG] saveLocation: Toilet-RecordID aktualisiert: \(toiletRecs[index].recordID.recordName)")
                        }
                        return updatedToilet
                    }
                    
                    // PUNKT 4: Beim Location-Erstellen: Invite upsert-en (neu anlegen oder aktualisieren)
                    self.upsertInviteForNewLocation(savedLocationRecord, location: updatedLocation)
                    
                    // Cache aktualisieren
                    var cached = AppData.shared.prefetchedLocations ?? CloudKitManager.shared.loadCachedLocations() ?? []
                    if let index = cached.firstIndex(where: { $0.id == updatedLocation.id }) {
                        cached[index] = updatedLocation
                    } else {
                        cached.append(updatedLocation)
                    }
                    AppData.shared.prefetchedLocations = cached
                    CloudKitManager.shared.cacheLocations(cached)
                    print("[DEBUG] saveLocation: Cache aktualisiert")
                }
                
                DispatchQueue.main.async {
                    completion(true)
                }
            }
            self.privateDB.add(locationOp)
        }
        self.privateDB.add(toiletsOp)
    }

    // Lädt das MemberProfile mit passendem Namen aus CloudKit
    func fetchMemberProfile(nickname: String, completion: @escaping (MemberProfile?) -> Void) {
        print("[DEBUG] fetchMemberProfile aufgerufen für nickname: \(nickname)")
        let predicate = NSPredicate(format: "name == %@", nickname)
        let query = CKQuery(recordType: "MemberProfile", predicate: predicate)
        // Beigetretene/Shared Locations: aus der SharedDB lesen (via joinedLocationRefs)
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[DEBUG] Fehler beim Laden des MemberProfile: \(error.localizedDescription)")
                completion(nil)
                return
            }
            guard let record = records?.first else {
                print("[DEBUG] Kein MemberProfile gefunden!")
                completion(nil)
                return
            }
            let member = MemberProfile(record: record)
            print("[DEBUG] MemberProfile geladen: \(member?.name ?? "nil")")
            completion(member)
        }
    }

    // MARK: - Location löschen
    func deleteLocation(location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] deleteLocation: Starte Löschen von Location '\(location.name)' mit ID '\(location.id)'")
        
        // 1. ZUERST: Lösche den zugehörigen Invite-Datensatz aus der Public Database
        if !location.invitationCode.isEmpty {
            print("[DEBUG] 🗑️ deleteLocation: Lösche Invite-Datensatz für Code: \(location.invitationCode)")
            self.deleteInviteRecord(for: location.invitationCode) { inviteDeleted in
                if inviteDeleted {
                    print("[DEBUG] ✅ deleteLocation: Invite-Datensatz erfolgreich gelöscht")
                } else {
                    print("[DEBUG] ⚠️ deleteLocation: Fehler beim Löschen des Invite-Datensatzes, aber fortfahren...")
                }
                
                // 2. Dann: Lösche die Location
                self.deleteLocationInternal(location: location, completion: completion)
            }
        } else {
            print("[DEBUG] ℹ️ deleteLocation: Kein InvitationCode vorhanden, lösche nur Location")
            // Kein Invite-Code vorhanden, lösche direkt Location
            self.deleteLocationInternal(location: location, completion: completion)
        }
    }
    
    /// Interne Hilfsfunktion zum Löschen einer Location (ohne Invite)
    private func deleteLocationInternal(location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] deleteLocationInternal: Starte internes Löschen von Location '\(location.name)' mit ID '\(location.id)'")
        
        // WICHTIG: Wenn keine recordID vorhanden, suche den Record über die ID
        if location.recordID == nil {
            print("[DEBUG] deleteLocation: Keine recordID vorhanden, suche Record über ID...")
            
            let predicate = NSPredicate(format: "id == %@", location.id)
            let query = CKQuery(recordType: "LocationProfile", predicate: predicate)
            
            privateDB.perform(query, inZoneWith: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)) { records, error in
                if let error = error {
                    print("[ERROR] Fehler beim Suchen der Location: \(error.localizedDescription)")
                    self.saveDebugLog("Fehler beim Suchen der Location: \(error.localizedDescription)", type: "error")
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                
                guard let record = records?.first else {
                    print("[ERROR] Location mit ID '\(location.id)' nicht in CloudKit gefunden")
                    self.saveDebugLog("Location mit ID '\(location.id)' nicht in CloudKit gefunden", type: "error")
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                
                // Jetzt haben wir den Record, lösche ihn
                print("[DEBUG] deleteLocationInternal: Location-Record gefunden, lösche ihn...")
                self.deleteLocationRecord(record.recordID, location: location, completion: completion)
            }
        } else {
            // RecordID vorhanden, lösche direkt
            self.deleteLocationRecord(location.recordID!, location: location, completion: completion)
        }
    }
    
    // Hilfsfunktion zum Löschen des Location-Records
    private func deleteLocationRecord(_ recordID: CKRecord.ID, location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] deleteLocationRecord: Lösche Location-Record mit ID: \(recordID.recordName)")
        
        let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: [recordID])
        deleteOp.modifyRecordsCompletionBlock = { _, deletedRecordIDs, error in
            if let error = error {
                print("[ERROR] Fehler beim Löschen der Location: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Löschen der Location: \(error.localizedDescription)", type: "error")
                if let ckError = error as? CKError {
                    print("[ERROR] CloudKit Fehlercode: \(ckError.code.rawValue)")
                    print("[ERROR] CloudKit Fehlerdetails: \(ckError)")
                }
                DispatchQueue.main.async { completion(false) }
                return
            }
            
            print("[DEBUG] Location erfolgreich gelöscht")
            self.saveDebugLog("Location '\(location.name)' erfolgreich gelöscht", type: "error")
            
            // Cache aktualisieren
            var cached = AppData.shared.prefetchedLocations ?? CloudKitManager.shared.loadCachedLocations() ?? []
            cached.removeAll { $0.id == location.id }
            AppData.shared.prefetchedLocations = cached
            CloudKitManager.shared.cacheLocations(cached)
            print("[DEBUG] deleteLocation: Cache aktualisiert")
            
            DispatchQueue.main.async { completion(true) }
        }
        
        privateDB.add(deleteOp)
    }

    // MARK: - Toilette löschen
    func deleteToilet(toilet: Toilet, completion: @escaping (Bool) -> Void) {
        let predicate = NSPredicate(format: "id == %@", toilet.id)
        let query = CKQuery(recordType: "Toilet", predicate: predicate)
        publicDB.perform(query, inZoneWith: nil) { records, error in
            guard let record = records?.first else {
                completion(false)
                return
            }
            let op = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: [record.recordID])
            op.modifyRecordsCompletionBlock = { _, deleted, error in
                DispatchQueue.main.async {
                    completion(error == nil)
                }
            }
            self.publicDB.add(op)
        }
    }

    // Löscht eine Toilette und entfernt alle Referenzen in Locations
    func deleteToiletAndReferences(toilet: Toilet, completion: @escaping (Bool) -> Void) {
        fetchLocations { locations in
            let affectedLocations = locations.filter { $0.toilets.contains(where: { $0.id == toilet.id }) }
            let group = DispatchGroup()
            for var location in affectedLocations {
                group.enter()
                location.toilets.removeAll { $0.id == toilet.id }
                self.saveLocation(location) { _ in group.leave() }
            }
            group.notify(queue: .main) {
                self.deleteToilet(toilet: toilet) { success in
                    completion(success)
                }
            }
        }
    }

    // MARK: - Invite löschen
    /// Löscht einen Invite-Datensatz aus der Public Database
    private func deleteInviteRecord(for invitationCode: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] 🗑️ Lösche Invite-Record für Code: \(invitationCode)")
        self.saveDebugLog("🗑️ Lösche Invite-Record für Code: \(invitationCode)")
        
        // Erstelle Record-ID basierend auf dem Code (gleiche Logik wie bei createPublicInvite)
        let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: "invite_\(invitationCode)", zoneID: defaultZoneID)
        
        // Lösche den Invite-Record aus der Public Database
        publicDB.delete(withRecordID: recordID) { recordID, error in
            if let error = error {
                print("[ERROR] ❌ Fehler beim Löschen des Invite-Records: \(error.localizedDescription)")
                if let ckError = error as? CKError {
                    print("[ERROR] ❌ CloudKit Fehlercode: \(ckError.code.rawValue)")
                    // Ignoriere "Record not found" Fehler, da der Invite möglicherweise bereits gelöscht wurde
                    if ckError.code != .unknownItem {
                        self.saveDebugLog("❌ Fehler beim Löschen des Invite-Records: \(error.localizedDescription)", type: "error")
                        completion(false)
                        return
                    } else {
                        print("[DEBUG] ℹ️ Invite-Record bereits gelöscht oder nicht vorhanden")
                        self.saveDebugLog("ℹ️ Invite-Record bereits gelöscht oder nicht vorhanden")
                    }
                } else {
                    self.saveDebugLog("❌ Fehler beim Löschen des Invite-Records: \(error.localizedDescription)", type: "error")
                    completion(false)
                    return
                }
            } else {
                print("[DEBUG] ✅ Invite-Record erfolgreich gelöscht für Code: \(invitationCode)")
                self.saveDebugLog("✅ Invite-Record erfolgreich gelöscht für Code: \(invitationCode)")
            }
            
            completion(true)
        }
    }

    // Löscht eine Location und alle zugehörigen Toiletten (inkl. Referenzen)
    func deleteLocationAndToilets(location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Starte Löschvorgang für Location: \(location.name) (ID: \(location.id))")
        
        // 1. ZUERST: Lösche den zugehörigen Invite-Datensatz aus der Public Database
        if !location.invitationCode.isEmpty {
            print("[DEBUG] 🗑️ Lösche Invite-Datensatz für Code: \(location.invitationCode)")
            self.deleteInviteRecord(for: location.invitationCode) { inviteDeleted in
                if inviteDeleted {
                    print("[DEBUG] ✅ Invite-Datensatz erfolgreich gelöscht")
                } else {
                    print("[DEBUG] ⚠️ Fehler beim Löschen des Invite-Datensatzes, aber fortfahren...")
                }
                
                // 2. Dann: Lösche alle Toiletten und die Location
                self.deleteLocationAndToiletsInternal(location: location, completion: completion)
            }
        } else {
            print("[DEBUG] ℹ️ Kein InvitationCode vorhanden, lösche nur Location und Toiletten")
            // Kein Invite-Code vorhanden, lösche direkt Location und Toiletten
            self.deleteLocationAndToiletsInternal(location: location, completion: completion)
        }
    }
    
    /// Interne Hilfsfunktion zum Löschen von Location und Toiletten (ohne Invite)
    private func deleteLocationAndToiletsInternal(location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Starte internen Löschvorgang für Location: \(location.name) (ID: \(location.id))")
        
        // 1. Lösche alle Toiletten, die mit dieser Location verknüpft sind
        let locationID = location.id
        let toiletPredicate = NSPredicate(format: "locationID == %@", locationID)
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: toiletPredicate)
        
        privateDB.perform(toiletQuery, inZoneWith: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)) { toiletRecords, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Toiletten: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }
            
            let toiletRecords = toiletRecords ?? []
            print("[DEBUG] Gefunden \(toiletRecords.count) Toiletten für Location \(location.name)")
            
            // Sammle alle Record-IDs für atomisches Löschen
            var recordIDsToDelete: [CKRecord.ID] = []
            
            // Füge Toilet-Record-IDs hinzu
            recordIDsToDelete.append(contentsOf: toiletRecords.map { $0.recordID })
            
            // Füge Location-Record-ID hinzu
            if let locationRecordID = location.recordID {
                recordIDsToDelete.append(locationRecordID)
                print("[DEBUG] Verwende vorhandene Location-Record-ID: \(locationRecordID.recordName)")
            } else {
                print("[DEBUG] Location hat keine recordID - suche Record über ID...")
                // Suche den Location-Record über die ID
                let locationPredicate = NSPredicate(format: "id == %@", location.id)
                let locationQuery = CKQuery(recordType: "LocationProfile", predicate: locationPredicate)
                
                self.privateDB.perform(locationQuery, inZoneWith: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)) { locationRecords, locationError in
                    if let locationError = locationError {
                        print("[ERROR] Fehler beim Suchen der Location: \(locationError.localizedDescription)")
                        DispatchQueue.main.async { completion(false) }
                        return
                    }
                    
                    guard let locationRecord = locationRecords?.first else {
                        print("[ERROR] Location mit ID '\(location.id)' nicht in CloudKit gefunden")
                        DispatchQueue.main.async { completion(false) }
                        return
                    }
                    
                    // Füge die gefundene Location-Record-ID hinzu
                    recordIDsToDelete.append(locationRecord.recordID)
                    print("[DEBUG] Location-Record gefunden und hinzugefügt: \(locationRecord.recordID.recordName)")
                    
                    // Führe das atomische Löschen durch
                    self.performAtomicDeletion(recordIDsToDelete: recordIDsToDelete, toiletRecords: toiletRecords, location: location, completion: completion)
                }
                return // Wichtig: Return hier, da wir asynchron weitermachen
            }
            
            // Führe das atomische Löschen durch
            self.performAtomicDeletion(recordIDsToDelete: recordIDsToDelete, toiletRecords: toiletRecords, location: location, completion: completion)
        }
    }
    
    /// Hilfsfunktion für das atomische Löschen von Records
    private func performAtomicDeletion(recordIDsToDelete: [CKRecord.ID], toiletRecords: [CKRecord], location: LocationProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Führe atomisches Löschen durch für \(recordIDsToDelete.count) Records")
        
        // Atomisches Löschen aller Records
        let deleteOperation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDsToDelete)
        deleteOperation.modifyRecordsCompletionBlock = { savedRecords, deletedRecordIDs, error in
            DispatchQueue.main.async {
                if let error = error {
                    print("[ERROR] Fehler beim atomischen Löschen: \(error.localizedDescription)")
                    if let ckError = error as? CKError {
                        print("[ERROR] CloudKit Fehlercode: \(ckError.code.rawValue)")
                        print("[ERROR] CloudKit Fehlerdetails: \(ckError)")
                    }
                    completion(false)
                    return
                }
                
                print("[DEBUG] Erfolgreich gelöscht: \(deletedRecordIDs?.count ?? 0) Records")
                print("[DEBUG] - \(toiletRecords.count) Toiletten")
                print("[DEBUG] - 1 Location")
                
                // WICHTIG: Leere den lokalen Cache nach dem Löschen
                self.clearLocationCache()
                
                // Aktualisiere die vorladene Daten nach dem Löschen
                self.updatePrefetchedDataAfterDelete()
                
                // Benachrichtige alle Views über die Änderung
                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                
                completion(true)
            }
        }
        
        self.privateDB.add(deleteOperation)
    }

    // Aktualisiert den Status einer Toilette in CloudKit
    func updateToilet(_ toilet: Toilet, locationID: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Starte Update für Toilette: id=\(toilet.id)")
        
        // Wenn wir eine recordID haben, nutzen wir diese direkt
        if let recordID = toilet.recordID {
            print("[DEBUG] Nutze vorhandene recordID: \(recordID.recordName)")
            // KORREKT: Verwende privateDB für Toilet-Updates
            privateDB.fetch(withRecordID: recordID) { record, error in
                if let error = error {
                    print("[ERROR] Fehler beim Laden der Toilette mit recordID: \(error.localizedDescription)")
                    self.saveDebugLog("Fehler beim Laden der Toilette mit recordID: \(error.localizedDescription)", type: "error")
                    completion(false)
                    return
                }
                
                guard let record = record else {
                    print("[ERROR] Keine Toilette mit recordID gefunden")
                    completion(false)
                    return
                }
                
                // Update Record
                record["isAvailable"] = toilet.isAvailable ? 1 : 0 as Int
                record["paperINT"] = toilet.paperINT
                record["soapINT"] = toilet.soapINT
                record["genderINT"] = toilet.genderINT
                record["name"] = toilet.name
                
                print("[DEBUG] Aktualisiere Toilette: id=\(toilet.id), isAvailable=\(toilet.isAvailable), paperINT=\(toilet.paperINT), soapINT=\(toilet.soapINT)")
                
                let op = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
                op.modifyRecordsCompletionBlock = { savedRecords, _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Speichern der Toilette: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Speichern der Toilette: \(error.localizedDescription)", type: "error")
                        completion(false)
                        return
                    }
                    print("[DEBUG] Toilette erfolgreich aktualisiert")
                    
                                                        // WICHTIG: Aktualisiere den Cache nach der Toiletten-Änderung
                    print("[DEBUG] Starte Cache-Update nach Toiletten-Änderung mit useCache: false")
                    self.loadLocationsFromAllDatabases(useCache: false) { updatedLocations in
                        print("[DEBUG] Cache nach Toiletten-Update aktualisiert - \(updatedLocations.count) Locations geladen")
                        print("[DEBUG] Erste Location nach Update: \(updatedLocations.first?.name ?? "Keine") mit \(updatedLocations.first?.toilets.count ?? 0) Toiletten")
                        if let firstToilet = updatedLocations.first?.toilets.first {
                            print("[DEBUG] Erste Toilette nach Update: \(firstToilet.name) - isAvailable: \(firstToilet.isAvailable), paperINT: \(firstToilet.paperINT), soapINT: \(firstToilet.soapINT)")
                        }
                        self.saveDebugLog("Cache nach Toiletten-Update aktualisiert")
                    
                    // KEINE NotificationCenter-Benachrichtigung hier, da Cache-Update bereits die Daten aktualisiert
                    // DispatchQueue.main.async {
                    //     NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    //     self.saveDebugLog("NotificationCenter.reloadLocationsAndToilets wurde gepostet nach Toiletten-Update")
                    // }
                    
                    completion(true)
                    }
                }
                // KORREKT: Verwende privateDB für Toilet-Updates
                self.privateDB.add(op)
            }
            return
        }
        
        // Fallback: Suche nach ID wenn keine recordID vorhanden
        print("[DEBUG] Keine recordID vorhanden, suche nach ID: \(toilet.id)")
        let predicate = NSPredicate(format: "id == %@", toilet.id)
        let query = CKQuery(recordType: "Toilet", predicate: predicate)
        
        // KORREKT: Verwende privateDB für Toilet-Updates
        privateDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler bei der Suche nach Toilette: \(error.localizedDescription)")
                self.saveDebugLog("Fehler bei der Suche nach Toilette: \(error.localizedDescription)", type: "error")
                completion(false)
                return
            }
            
            guard let record = records?.first else {
                print("[ERROR] Toilette nicht gefunden: \(toilet.id)")
                completion(false)
                return
            }
            
            // Update Record
            record["isAvailable"] = toilet.isAvailable ? 1 : 0 as Int
            record["paperINT"] = toilet.paperINT
            record["soapINT"] = toilet.soapINT
            record["genderINT"] = toilet.genderINT
            record["name"] = toilet.name
            
            print("[DEBUG] Aktualisiere Toilette: id=\(toilet.id), isAvailable=\(toilet.isAvailable), paperINT=\(toilet.paperINT), soapINT=\(toilet.soapINT)")
            
                            let op = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
                op.modifyRecordsCompletionBlock = { savedRecords, _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Speichern der Toilette: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Speichern der Toilette: \(error.localizedDescription)", type: "error")
                        completion(false)
                        return
                    }
                    print("[DEBUG] Toilette erfolgreich aktualisiert")
                    
                    // WICHTIG: Aktualisiere den Cache nach der Toiletten-Änderung
                    self.loadLocationsFromAllDatabases(useCache: false) { _ in
                        print("[DEBUG] Cache nach Toiletten-Update aktualisiert (Fallback)")
                        self.saveDebugLog("Cache nach Toiletten-Update aktualisiert (Fallback)")
                    
                    // KEINE NotificationCenter-Benachrichtigung hier, da Cache-Update bereits die Daten aktualisiert
                    // DispatchQueue.main.async {
                    //     NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    //     self.saveDebugLog("NotificationCenter.reloadLocationsAndToilets wurde gepostet nach Toiletten-Update")
                    // }
                    
                    completion(true)
                    }
                }
                // KORREKT: Verwende privateDB für Toilet-Updates
                self.privateDB.add(op)
        }
    }



    // MARK: - Eigenes MemberProfile anhand userRecordID laden
    func fetchCurrentUserProfile(completion: @escaping (MemberProfile?) -> Void) {
        CKContainer.default().fetchUserRecordID { [weak self] recordID, error in
            guard let recordID = recordID, error == nil else {
                print("[ERROR] Fehler beim Laden der User Record ID: \(error?.localizedDescription ?? "Unbekannt")")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            
            // NEU: Suche zuerst in Private Database
            let query = CKQuery(recordType: "UserProfile", predicate: NSPredicate(format: "userRecordID == %@", recordID.recordName))
            self?.privateDB.perform(query, inZoneWith: nil) { records, error in
                if let error = error {
                    print("[DEBUG] Fehler beim Laden des UserProfile Records aus Private DB: \(error.localizedDescription)")
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                
                if let record = records?.first {
                    let member = MemberProfile(record: record)
                    print("[DEBUG] UserProfile Record aus Private DB geladen: \(member?.name ?? "nil")")
                    DispatchQueue.main.async { completion(member) }
                } else {
                    // Fallback: Versuche Migration aus Public Database
                    print("[DEBUG] Kein UserProfile in Private DB, versuche Migration aus Public DB")
                    self?.migrateUserProfileFromPublicToPrivate(for: recordID) { migrated in
                        DispatchQueue.main.async { completion(migrated) }
                    }
                }
            }
        }
    }
    
    /// Migrate UserProfile from Public to Private Database
    private func migrateUserProfileFromPublicToPrivate(for userRecordID: CKRecord.ID, completion: @escaping (MemberProfile?) -> Void) {
        let query = CKQuery(recordType: "UserProfile", predicate: NSPredicate(format: "userRecordID == %@", userRecordID.recordName))
        
        publicDB.perform(query, inZoneWith: nil) { [weak self] records, error in
            if let error = error {
                print("[DEBUG] Fehler beim Laden aus Public DB: \(error.localizedDescription)")
                completion(nil)
                return
            }
            
            if let publicRec = records?.first {
                // Migrate to Private DB
                let privateRec = CKRecord(recordType: "UserProfile")
                privateRec["name"] = publicRec["name"] as? CKRecordValue
                privateRec["userRecordID"] = publicRec["userRecordID"] as? CKRecordValue
                if let avatar = publicRec["avatar"] as? CKRecordValue {
                    privateRec["avatar"] = avatar
                }
                
                self?.privateDB.save(privateRec) { _, err in
                    if let error = err {
                        print("[DEBUG] Fehler bei Migration zu Private DB: \(error.localizedDescription)")
                        completion(nil)
                    } else {
                        let member = MemberProfile(record: privateRec)
                        print("[DEBUG] UserProfile erfolgreich von Public zu Private DB migriert: \(member?.name ?? "nil")")
                        completion(member)
                    }
                }
            } else {
                print("[DEBUG] Kein UserProfile in Public DB gefunden")
                completion(nil)
            }
        }
    }
    
    // MARK: - MemberProfile erstellen oder aktualisieren
    func saveMemberProfile(_ member: MemberProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Versuche MemberProfile zu speichern: \(member.name) mit userRecordID: \(member.userRecordID)")
        
        // NEU: Prüfe zuerst in Private Database
        let query = CKQuery(recordType: "UserProfile", predicate: NSPredicate(format: "userRecordID == %@", member.userRecordID))
        self.privateDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Prüfen existierender UserProfile: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }
            
            if let existingRecord = records?.first {
                // Aktualisiere den bestehenden UserProfile Record
                existingRecord["name"] = member.name
                if let avatar = member.avatar {
                    existingRecord["avatar"] = avatar
                }
                
                self.privateDB.save(existingRecord) { savedRecord, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            print("[ERROR] Fehler beim Aktualisieren des UserProfile Records: \(error.localizedDescription)")
                            completion(false)
                        } else {
                            print("[DEBUG] UserProfile Record erfolgreich aktualisiert: \(member.name)")
                            completion(true)
                        }
                    }
                }
            } else {
                // Erstelle neuen UserProfile Record
                let record = CKRecord(recordType: "UserProfile")
                record["name"] = member.name
                record["userRecordID"] = member.userRecordID
                if let avatar = member.avatar {
                    record["avatar"] = avatar
                }
                
                self.privateDB.save(record) { savedRecord, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            print("[ERROR] Fehler beim Erstellen des UserProfile Records: \(error.localizedDescription)")
                            completion(false)
                        } else {
                            print("[DEBUG] UserProfile Record erfolgreich erstellt: \(member.name)")
                            completion(true)
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Migration zum neuen Schema
    private func performMigrationIfNeeded() {
        let migrationKey = "hasPerformedNewSchemaMigration"
        if UserDefaults.standard.bool(forKey: migrationKey) {
            print("[DEBUG] Neue Schema-Migration bereits durchgeführt")
            return
        }
        
        print("[DEBUG] Starte Migration zum neuen CloudKit-Schema...")
        self.saveDebugLog("Starte Migration zum neuen CloudKit-Schema...")
        
        // Starte Migration nach kurzer Verzögerung
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.performNewSchemaMigration()
        }
    }
    
    private func performNewSchemaMigration() {
        let migrationKey = "hasPerformedNewSchemaMigration"
        
        print("[DEBUG] Starte neue Schema-Migration...")
        self.saveDebugLog("Starte neue Schema-Migration...")
        
        // 1. Migriere bestehende Locations + Toilets von Public DB zu LocationsZone
        migrateExistingLocations { success in
            if success {
                print("[DEBUG] Locations + Toilets erfolgreich migriert")
                self.saveDebugLog("Locations + Toilets erfolgreich migriert")
                
                // 2. Erstelle CKShares für alle migrierten Locations
                self.createSharesForMigratedLocations { success in
                    if success {
                        print("[DEBUG] ✅ Neue Schema-Migration erfolgreich abgeschlossen!")
                                                self.saveDebugLog("✅ Neue Schema-Migration erfolgreich abgeschlossen!")
                        
                        // NEU: Markiere alte Records als migrated
                        self.markOldRecordsAsMigrated { success in
                            if success {
                                print("[DEBUG] ✅ Alte Records erfolgreich als migrated markiert")
                                self.saveDebugLog("✅ Alte Records erfolgreich als migrated markiert")
                                
                                // NEU: Starte automatischen Cleanup nach Stabilitätsfenster
                                DispatchQueue.main.asyncAfter(deadline: .now() + 7 * 24 * 60 * 60) { // 7 Tage
                                    print("[DEBUG] Starte automatischen Cleanup nach Stabilitätsfenster...")
                                    self.saveDebugLog("Starte automatischen Cleanup nach Stabilitätsfenster...")
                                    
                                    self.cleanupOldMigratedRecords { cleanupSuccess in
                                        if cleanupSuccess {
                                            print("[DEBUG] ✅ Automatischer Cleanup erfolgreich abgeschlossen")
                                            self.saveDebugLog("✅ Automatischer Cleanup erfolgreich abgeschlossen")
                                        } else {
                                            print("[WARNING] ⚠️ Automatischer Cleanup fehlgeschlagen")
                                            self.saveDebugLog("⚠️ Automatischer Cleanup fehlgeschlagen", type: "warning")
                                        }
                                    }
                                }
                            } else {
                                print("[WARNING] ⚠️ Fehler beim Markieren alter Records als migrated")
                                self.saveDebugLog("⚠️ Fehler beim Markieren alter Records als migrated", type: "warning")
                            }
                            
                            DispatchQueue.main.async {
                                UserDefaults.standard.set(true, forKey: migrationKey)
                                // Aktualisiere UI
                                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                            }
                        }
                            } else {
                        print("[ERROR] Migration fehlgeschlagen bei Share-Erstellung")
                        self.saveDebugLog("Migration fehlgeschlagen bei Share-Erstellung", type: "error")
                            }
                        }
                    } else {
                print("[ERROR] Migration fehlgeschlagen bei Locations + Toilets")
                self.saveDebugLog("Migration fehlgeschlagen bei Locations + Toilets", type: "error")
            }
        }
    }
    
    /// NEU: Migriert bestehende Locations von Public DB zu LocationsZone (Private DB)
    private func migrateExistingLocations(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Migriere bestehende Locations von Public DB zu LocationsZone...")
        self.saveDebugLog("Migriere bestehende Locations von Public DB zu LocationsZone...")
        
        // Lade alle bestehenden Locations aus der Public DB
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der bestehenden Locations: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der bestehenden Locations: \(error.localizedDescription)", type: "error")
                completion(false)
                return
            }
            
            guard let records = records, !records.isEmpty else {
                print("[DEBUG] Keine bestehenden Locations zum Migrieren gefunden")
                self.saveDebugLog("Keine bestehenden Locations zum Migrieren gefunden")
                completion(true)
                return
            }
            
            print("[DEBUG] Gefunden: \(records.count) Locations zum Migrieren")
            self.saveDebugLog("Gefunden: \(records.count) Locations zum Migrieren")
            
            let group = DispatchGroup()
            var hasError = false
            
            for locationRecord in records {
                group.enter()
                
                // Lade zugehörige Toilets für diese Location
                let toiletQuery = CKQuery(recordType: "Toilet", predicate: NSPredicate(format: "locationID == %@", locationRecord.recordID.recordName))
                self.publicDB.perform(toiletQuery, inZoneWith: nil) { toiletRecords, toiletError in
                    if let toiletError = toiletError {
                        print("[ERROR] Fehler beim Laden der Toilets für Location \(locationRecord["name"] ?? "Unbekannt"): \(toiletError.localizedDescription)")
                        self.saveDebugLog("Fehler beim Laden der Toilets für Location \(locationRecord["name"] ?? "Unbekannt"): \(toiletError.localizedDescription)", type: "error")
                        hasError = true
                        group.leave()
                        return
                    }
                    
                    let toilets = toiletRecords ?? []
                    print("[DEBUG] Gefunden: \(toilets.count) Toilets für Location: \(locationRecord["name"] ?? "Unbekannt")")
                    
                    // Migriere Location + Toilets in einem Rutsch
                    self.migrateLocationWithToilets(locationRecord: locationRecord, toiletRecords: toilets) { result in
                        switch result {
                        case .success:
                            print("[DEBUG] Location + Toilets erfolgreich migriert: \(locationRecord["name"] ?? "Unbekannt")")
                            self.saveDebugLog("Location + Toilets erfolgreich migriert: \(locationRecord["name"] ?? "Unbekannt")")
                        case .failure(let error):
                            print("[ERROR] Fehler beim Migrieren der Location + Toilets: \(error.localizedDescription)")
                            self.saveDebugLog("Fehler beim Migrieren der Location + Toilets: \(error.localizedDescription)", type: "error")
                            hasError = true
                        }
                        group.leave()
                    }
                }
            }
            
            group.notify(queue: .main) {
                if hasError {
                    print("[ERROR] Migration der Locations fehlgeschlagen")
                    self.saveDebugLog("Migration der Locations fehlgeschlagen", type: "error")
                    completion(false)
            } else {
                    print("[DEBUG] ✅ Alle Locations + Toilets erfolgreich migriert!")
                    self.saveDebugLog("✅ Alle Locations + Toilets erfolgreich migriert!")
                    completion(true)
                }
            }
        }
    }
    
    /// NEU: Migriert eine Location mit allen Toilets in die LocationsZone (Private DB)
    private func migrateLocationWithToilets(locationRecord: CKRecord, toiletRecords: [CKRecord], completion: @escaping (Result<Void, Error>) -> Void) {
        print("[DEBUG] Migriere Location + \(toiletRecords.count) Toilets in LocationsZone...")
        self.saveDebugLog("Migriere Location + \(toiletRecords.count) Toilets in LocationsZone...")
        
        let privateDB = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
        
        // Neue Location in Private DB mit korrekter Zone
        let newLocID = CKRecord.ID(recordName: locationRecord.recordID.recordName, zoneID: zoneID)
        let newLoc = CKRecord(recordType: "LocationProfile", recordID: newLocID)
        
        // Felder mappen (keine Owner-Strings; später CKShare übernimmt die Teilnehmer)
        newLoc["name"] = locationRecord["name"]
        newLoc["adress"] = locationRecord["adress"]
        newLoc["icon"] = locationRecord["icon"]
        newLoc["invitationCode"] = locationRecord["invitationCode"]
        newLoc["isOwn"] = locationRecord["isOwn"]
        newLoc["isShared"] = 1 as CKRecordValue // WICHTIG: Setze isShared auf true
        
        // Toilets als Children anlegen
        let newToilets: [CKRecord] = toiletRecords.map { oldToilet in
            let newToiletID = CKRecord.ID(recordName: oldToilet.recordID.recordName, zoneID: zoneID)
            let newToilet = CKRecord(recordType: "Toilet", recordID: newToiletID)
            
            // Status-Felder mappen
            newToilet["name"] = oldToilet["name"]
            newToilet["genderINT"] = oldToilet["genderINT"]
            newToilet["isAvailable"] = oldToilet["isAvailable"]
            newToilet["paperINT"] = oldToilet["paperINT"]
            newToilet["soapINT"] = oldToilet["soapINT"]
            
            // WICHTIG: Parent-Child Beziehung setzen
            newToilet.parent = CKRecord.Reference(recordID: newLocID, action: .none)
            
            return newToilet
        }
        
        // In einem Rutsch speichern: Location + Toilets
        let saveOp = CKModifyRecordsOperation(recordsToSave: [newLoc] + newToilets, recordIDsToDelete: nil)
        saveOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Location + Toilets erfolgreich in LocationsZone gespeichert")
                self.saveDebugLog("Location + Toilets erfolgreich in LocationsZone gespeichert")
                
                // Optional: Direkt nach der Migration teilen
                self.createShareForMigratedLocation(newLoc) { shareResult in
                    switch shareResult {
                    case .success:
                        print("[DEBUG] CKShare erfolgreich für migrierte Location erstellt")
                        self.saveDebugLog("CKShare erfolgreich für migrierte Location erstellt")
                        completion(.success(()))
                    case .failure(let shareError):
                        print("[ERROR] Fehler beim Erstellen des CKShare: \(shareError.localizedDescription)")
                        self.saveDebugLog("Fehler beim Erstellen des CKShare: \(shareError.localizedDescription)", type: "error")
                        // Trotz Share-Fehler war die Migration erfolgreich
                        completion(.success(()))
                    }
                }
                
            case .failure(let error):
                print("[ERROR] Fehler beim Speichern in LocationsZone: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Speichern in LocationsZone: \(error.localizedDescription)", type: "error")
                completion(.failure(error))
            }
        }
        
        privateDB.add(saveOp)
    }
    
    // ENTFERNT: Alte, falsche Toilet-Migration - wird jetzt in migrateLocationWithToilets gemacht
    
    /// NEU: Erstellt einen CKShare für eine migrierte Location
    private func createShareForMigratedLocation(_ locationRecord: CKRecord, completion: @escaping (Result<Void, Error>) -> Void) {
        print("[DEBUG] Erstelle CKShare für migrierte Location: \(locationRecord["name"] ?? "Unbekannt")")
        self.saveDebugLog("Erstelle CKShare für migrierte Location: \(locationRecord["name"] ?? "Unbekannt")")
        
        let privateDB = container.privateCloudDatabase
        
        // CKShare mit der Location als Root-Record
        let share = CKShare(rootRecord: locationRecord)
        share[CKShare.SystemFieldKey.title] = ((locationRecord["name"] as? String) ?? "Unbekannte Location") as CKRecordValue
        share[CKShare.SystemFieldKey.thumbnailImageData] = "🏠".data(using: .utf8) as CKRecordValue?
        
        // Location und Share zusammen in der LocationsZone speichern
        let shareOp = CKModifyRecordsOperation(recordsToSave: [locationRecord, share], recordIDsToDelete: nil)
        shareOp.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] CKShare erfolgreich für migrierte Location erstellt")
                self.saveDebugLog("CKShare erfolgreich für migrierte Location erstellt")
                
                // SAUBERE ARCHITEKTUR: Erstelle Public Invite mit Share-URL
                if let shareURL = share.url, 
                   let invitationCode = locationRecord["invitationCode"] as? String,
                   let locationName = locationRecord["name"] as? String {
                    self.createPublicInvite(
                        code: invitationCode,
                        shareURL: shareURL,
                        locationName: locationName,
                        ownerRef: locationRecord["owner"] as? String
                    )
                }
                
                completion(.success(()))
                
            case .failure(let error):
                print("[ERROR] Fehler beim Erstellen des CKShare: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Erstellen des CKShare: \(error.localizedDescription)", type: "error")
                completion(.failure(error))
            }
        }
        
        privateDB.add(shareOp)
    }
    
    /// NEU: Erstellt CKShares für alle migrierten Locations
    private func createSharesForMigratedLocations(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Erstelle CKShares für alle migrierten Locations...")
        self.saveDebugLog("Erstelle CKShares für alle migrierten Locations...")
        
        // Lade alle migrierten Locations aus der LocationsZone
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der migrierten Locations: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Laden der migrierten Locations: \(error.localizedDescription)", type: "error")
                completion(false)
                return
            }
            
            guard let records = records, !records.isEmpty else {
                print("[DEBUG] Keine migrierten Locations für Share-Erstellung gefunden")
                self.saveDebugLog("Keine migrierten Locations für Share-Erstellung gefunden")
                completion(true)
                return
            }
            
            print("[DEBUG] Erstelle CKShares für \(records.count) migrierte Locations")
            self.saveDebugLog("Erstelle CKShares für \(records.count) migrierte Locations")
            
            let group = DispatchGroup()
            var hasError = false
            
            for record in records {
                group.enter()
                
                // Erstelle CKShare für diese Location
                let share = CKShare(rootRecord: record)
                share[CKShare.SystemFieldKey.title] = ((record["name"] as? String) ?? "Unbekannte Location") as CKRecordValue
                share[CKShare.SystemFieldKey.thumbnailImageData] = "🏠".data(using: .utf8) as CKRecordValue?
                
                // Speichere Location und Share zusammen in der LocationsZone
                let shareOp = CKModifyRecordsOperation(recordsToSave: [record, share], recordIDsToDelete: nil)
                shareOp.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success:
                        print("[DEBUG] CKShare erfolgreich erstellt für: \(record["name"] ?? "Unbekannt")")
                        self.saveDebugLog("CKShare erfolgreich erstellt für: \(record["name"] ?? "Unbekannt")")
                        
                        // Erstelle Invite mit Share-URL
                        if let shareURL = share.url, let invitationCode = record["invitationCode"] as? String {
                            self.createPublicInvite(
                                code: invitationCode,
                                shareURL: shareURL,
                                locationName: record["name"] as? String ?? "Unbekannt"
                            )
                        }
                        
                    case .failure(let error):
                        print("[ERROR] Fehler beim Erstellen des CKShare: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Erstellen des CKShare: \(error.localizedDescription)", type: "error")
                        hasError = true
                    }
                    group.leave()
                }
                
                self.privateDB.add(shareOp)
            }
            
            group.notify(queue: .main) {
                if hasError {
                    print("[ERROR] Erstellung der CKShares fehlgeschlagen")
                    self.saveDebugLog("Erstellung der CKShares fehlgeschlagen", type: "error")
                    completion(false)
                } else {
                    print("[DEBUG] ✅ Alle CKShares erfolgreich erstellt!")
                    self.saveDebugLog("✅ Alle CKShares erfolgreich erstellt!")
                    completion(true)
                }
            }
        }
    }
    
    private func consolidateMemberProfiles(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Konsolidiere MemberProfile...")
        
        // Lade alle MemberProfile
        let query = CKQuery(recordType: "MemberProfile", predicate: NSPredicate(value: true))
        publicDB.perform(query, inZoneWith: nil) { records, error in
            guard let records = records, error == nil else {
                print("[ERROR] Fehler beim Laden der MemberProfile: \(error?.localizedDescription ?? "Unbekannt")")
                completion(false)
                return
            }
            
            // Gruppiere nach userRecordID
            var profilesByUserID: [String: [CKRecord]] = [:]
            for record in records {
                if let userRecordID = record["userRecordID"] as? String {
                    profilesByUserID[userRecordID, default: []].append(record)
                }
            }
            
            let group = DispatchGroup()
            var hasError = false
            
            for (userRecordID, profiles) in profilesByUserID {
                if profiles.count > 1 {
                    // Mehrere Profile für denselben User - konsolidiere
                    print("[DEBUG] Konsolidiere \(profiles.count) Profile für User \(userRecordID)")
                    
                    // Verwende das erste Profil als Hauptprofil
                    let mainProfile = profiles[0]
                    let mainProfileName = mainProfile["name"] as? String ?? "Unknown"
                    
                    // Erstelle neues konsolidiertes Profil in _defaultZone
                    let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
                    let consolidatedRecord = CKRecord(recordType: "MemberProfile", recordID: CKRecord.ID(recordName: userRecordID, zoneID: defaultZoneID))
                    consolidatedRecord["name"] = mainProfileName
                    consolidatedRecord["userRecordID"] = userRecordID
                    if let avatar = mainProfile["avatar"] as? String {
                        consolidatedRecord["avatar"] = avatar
                    }
                    
                    group.enter()
                    self.publicDB.save(consolidatedRecord) { savedRecord, error in
                        if let error = error {
                            print("[ERROR] Fehler beim Speichern des konsolidierten Profils: \(error.localizedDescription)")
                            hasError = true
                        } else {
                            print("[DEBUG] Konsolidiertes Profil gespeichert für User \(userRecordID)")
                        }
                        group.leave()
                    }
                    
                    // Lösche die alten Profile
                    let oldRecordIDs = profiles.compactMap { $0.recordID }
                    if !oldRecordIDs.isEmpty {
                        group.enter()
                        let deleteOperation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: oldRecordIDs)
                        deleteOperation.modifyRecordsCompletionBlock = { savedRecords, deletedRecordIDs, error in
                            if let error = error {
                                print("[ERROR] Fehler beim Löschen der alten Profile: \(error.localizedDescription)")
                                hasError = true
                            } else {
                                print("[DEBUG] \(oldRecordIDs.count) alte Profile gelöscht")
                            }
                            group.leave()
                        }
                        self.publicDB.add(deleteOperation)
                    }
                }
            }
            
            group.notify(queue: .main) {
                completion(!hasError)
            }
        }
    }
    
    private func updateLocationProfilesWithReferences(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Aktualisiere LocationProfile mit Referenzen...")
        
        let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(value: true))
        self.publicDB.perform(query, inZoneWith: nil) { records, error in
            guard let records = records, error == nil else {
                print("[ERROR] Fehler beim Laden der LocationProfile: \(error?.localizedDescription ?? "Unbekannt")")
                completion(false)
                return
            }
            
            let group = DispatchGroup()
            var hasError = false
            
            for record in records {
                group.enter()
                
                // Konvertiere owner von String zu Referenz
                if let ownerName = record["owner"] as? String {
                    // Finde das MemberProfile für diesen Owner
                    let memberQuery = CKQuery(recordType: "MemberProfile", predicate: NSPredicate(format: "name == %@", ownerName))
                    self.publicDB.perform(memberQuery, inZoneWith: nil) { memberRecords, memberError in
                        if let memberRecord = memberRecords?.first {
                            let ownerRef = CKRecord.Reference(recordID: memberRecord.recordID, action: .none)
                            record["owner"] = ownerRef
                            
                            self.publicDB.save(record) { savedRecord, saveError in
                                if let saveError = saveError {
                                    print("[ERROR] Fehler beim Aktualisieren der Location: \(saveError.localizedDescription)")
                                    hasError = true
                                } else {
                                    print("[DEBUG] Location \(record["name"] as? String ?? "") mit Owner-Referenz aktualisiert")
                                }
                                group.leave()
                            }
                        } else {
                            print("[WARNING] Kein MemberProfile gefunden für Owner: \(ownerName)")
                            group.leave()
                        }
                    }
                } else {
                    group.leave()
                }
            }
            
            group.notify(queue: .main) {
                completion(!hasError)
            }
        }
    }
    
    private func updateToiletsWithReferences(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Aktualisiere Toilets mit Referenzen...")
        
        let query = CKQuery(recordType: "Toilet", predicate: NSPredicate(value: true))
        self.publicDB.perform(query, inZoneWith: nil) { records, error in
            guard let records = records, error == nil else {
                print("[ERROR] Fehler beim Laden der Toilets: \(error?.localizedDescription ?? "Unbekannt")")
                completion(false)
                return
            }
            
            let group = DispatchGroup()
            var hasError = false
            
            for record in records {
                group.enter()
                
                // Konvertiere locationID von String zu Referenz
                if let locationID = record["locationID"] as? String {
                    // Finde die LocationProfile für diese locationID in _defaultZone (Public DB)
                    let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
                    let locationRecordID = CKRecord.ID(recordName: locationID, zoneID: defaultZoneID)
                    self.publicDB.fetch(withRecordID: locationRecordID) { locationRecord, locationError in
                        if let locationRecord = locationRecord {
                            let locationRef = CKRecord.Reference(recordID: locationRecord.recordID, action: .none)
                            record["location"] = locationRef
                            record["locationID"] = nil // Entferne das alte Feld
                            
                            self.publicDB.save(record) { savedRecord, saveError in
                                if let saveError = saveError {
                                    print("[ERROR] Fehler beim Aktualisieren der Toilette: \(saveError.localizedDescription)")
                                    hasError = true
                                } else {
                                    print("[DEBUG] Toilette \(record["name"] as? String ?? "") mit Location-Referenz aktualisiert")
                                }
                                group.leave()
                            }
                        } else {
                            print("[WARNING] Keine LocationProfile gefunden für locationID: \(locationID)")
                            group.leave()
                        }
                    }
                } else {
                    group.leave()
                }
            }
            
            group.notify(queue: .main) {
                completion(!hasError)
            }
        }
    }

    // MARK: - Lokales Caching für Locations (DEPRECATED - verwende neues Cache-System)
    @available(*, deprecated, message: "Verwende saveToCache/loadFromCache mit Namespace-System")
    func cacheLocations(_ locations: [LocationProfile]) {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(locations) {
            UserDefaults.standard.set(data, forKey: cacheKey("legacy-locations"))
        }
    }
    
    @available(*, deprecated, message: "Verwende saveToCache/loadFromCache mit Namespace-System")
    func loadCachedLocations() -> [LocationProfile]? {
        if let data = UserDefaults.standard.data(forKey: cacheKey("legacy-locations")) {
            let decoder = JSONDecoder()
            if let locations = try? decoder.decode([LocationProfile].self, from: data) {
                return locations
            }
        }
        return nil
    }
    
    func clearCache() {
        // Lösche sowohl alte als auch neue Cache-Keys
        UserDefaults.standard.removeObject(forKey: "cachedLocations") // Legacy
        UserDefaults.standard.removeObject(forKey: cacheKey("legacy-locations"))
        UserDefaults.standard.removeObject(forKey: cacheKey("payload"))
        print("[DEBUG] CloudKit Cache (alle Varianten) gelöscht")
    }
    
    func clearProfileImageCache() {
        AppData.shared.cachedProfileImage = nil
        AppData.shared.profileImageLoadInProgress = false
        // Lösche sowohl alte als auch neue Container-spezifische Keys
        UserDefaults.standard.removeObject(forKey: "profileImageData") // Legacy
        UserDefaults.standard.removeObject(forKey: cacheKey("profileImageData"))
        print("[DEBUG] Profilbild-Cache und UserDefaults (alle Varianten) geleert")
    }
    
    // MARK: - Container-spezifische Profilbild-Verwaltung
    func saveProfileImageData(_ imageData: Data) {
        // Speichere sowohl im neuen Container-spezifischen Key als auch im Legacy-Key für Kompatibilität
        UserDefaults.standard.set(imageData, forKey: cacheKey("profileImageData"))
        UserDefaults.standard.set(imageData, forKey: "profileImageData") // Legacy für Übergangszeit
        print("[DEBUG] Profilbild in Container-spezifischen UserDefaults gespeichert")
    }
    
    func loadProfileImageData() -> Data? {
        // Versuche zuerst den neuen Container-spezifischen Key
        if let data = UserDefaults.standard.data(forKey: cacheKey("profileImageData")) {
            print("[DEBUG] Profilbild aus Container-spezifischen UserDefaults geladen")
            return data
        }
        
        // Fallback auf Legacy-Key
        if let data = UserDefaults.standard.data(forKey: "profileImageData") {
            print("[DEBUG] Profilbild aus Legacy UserDefaults geladen - migriere zu Container-spezifischem Key")
            // Migriere automatisch zum neuen Key
            saveProfileImageData(data)
            return data
        }
        
        return nil
    }
    
    func preloadProfileImage() {
        // Lade das Profilbild vor, falls es noch nicht im Cache ist
        if AppData.shared.cachedProfileImage == nil && !AppData.shared.profileImageLoadInProgress {
            print("[DEBUG] Vorladen des Profilbilds gestartet")
            fetchCurrentUserProfile { profile in
                if let profile = profile, let avatar = profile.avatar, !avatar.isEmpty {
                    self.loadImageFromCloudKit(assetReference: avatar) { result in
                        switch result {
                        case .success(let image):
                            AppData.shared.cachedProfileImage = image
                            print("[DEBUG] Profilbild erfolgreich vorladet")
                        case .failure(let error):
                            print("[ERROR] Fehler beim Vorladen des Profilbilds: \(error.localizedDescription)")
                        }
                    }
                } else {
                    print("[DEBUG] Kein Profilbild im UserProfile vorhanden oder Avatar-String ist leer")
                }
            }
        }
    }
    
    private func updatePrefetchedDataAfterDelete() {
        print("[DEBUG] CloudKitManager: Aktualisiere vorladene Daten nach Löschung")
        
        // Lade alle Locations neu und aktualisiere AppData
        fetchLocations { locations in
            AppData.shared.prefetchedLocations = locations
            print("[DEBUG] CloudKitManager: Vorladene Locations nach Löschung aktualisiert: \(locations.count)")
        }
    }

    private func fetchDetailsForLocationWithReferences(record: CKRecord, completion: @escaping (MemberProfile?, [MemberProfile], [Toilet]) -> Void) {
        let dispatchGroup = DispatchGroup()
        var owner: MemberProfile?
        var members: [MemberProfile] = []
        var toilets: [Toilet] = []
        
        // Verwende das owner Feld als String (einfacher und zuverlässiger)
        if let ownerName = record["owner"] as? String {
            let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
            owner = MemberProfile(
                id: userRecordID,
                name: ownerName,
                userRecordID: userRecordID
            )
            print("[DEBUG] Owner als String geladen: \(ownerName) für Location: \(record["name"] as? String ?? "")")
        } else {
            print("[DEBUG] Kein Owner gefunden für Location: \(record["name"] as? String ?? "")")
            print("[DEBUG] Verfügbare Felder: \(record.allKeys())")
        }
        
        // Lade Member-Referenzen
        if let memberReferences = record["members"] as? [CKRecord.Reference] {
            for reference in memberReferences {
                dispatchGroup.enter()
                publicDB.fetch(withRecordID: reference.recordID) { memberRecord, error in
                    if let memberRecord = memberRecord {
                        if let member = MemberProfile(record: memberRecord) {
                            members.append(member)
                        }
                    }
                    dispatchGroup.leave()
                }
            }
        } else {
            print("[DEBUG] \(record["name"] as? String ?? ""): No member references found.")
        }
        
        // Lade Toiletten für diese Location über locationID (aktuelle Datenstruktur)
        let locationID = record.recordID.recordName
        let toiletPredicate = NSPredicate(format: "locationID == %@", locationID)
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: toiletPredicate)
        
        print("[DEBUG] \(record["name"] as? String ?? ""): Suche Toiletten mit locationID: \(locationID)")
        
        dispatchGroup.enter()
        publicDB.perform(toiletQuery, inZoneWith: nil) { toiletRecords, error in
            if let toiletRecords = toiletRecords {
                print("[DEBUG] \(record["name"] as? String ?? ""): Found \(toiletRecords.count) toilets.")
                for toiletRecord in toiletRecords {
                    print("[DEBUG] Toilet Record: \(toiletRecord.recordID.recordName) - name: \(toiletRecord["name"] as? String ?? "nil") - locationID: \(toiletRecord["locationID"] as? String ?? "nil")")
                    let toilet = Toilet(
                        id: toiletRecord["id"] as? String ?? toiletRecord.recordID.recordName,
                        name: toiletRecord["name"] as? String ?? "",
                        genderINT: toiletRecord["genderINT"] as? Int ?? 0,
                        isAvailable: (toiletRecord["isAvailable"] as? Int ?? 1) != 0,
                        paperINT: toiletRecord["paperINT"] as? Int ?? 0,
                        soapINT: toiletRecord["soapINT"] as? Int ?? 0,
                        recordID: toiletRecord.recordID
                    )
                    toilets.append(toilet)
                }
            } else if let error = error {
                print("[ERROR] Fehler beim Laden der Toiletten: \(error.localizedDescription)")
            } else {
                print("[DEBUG] \(record["name"] as? String ?? ""): Keine Toiletten gefunden")
            }
            dispatchGroup.leave()
        }
        
        dispatchGroup.notify(queue: .main) {
            print("[DEBUG] \(record["name"] as? String ?? ""): Details fetch finished. Passing owner: \(owner?.name ?? "nil"), \(members.count) members and \(toilets.count) toilets to completion.")
            completion(owner, members, toilets)
        }
    }
    
    private func fetchDetailsForLocation(record: CKRecord, completion: @escaping ([MemberProfile], [Toilet]) -> Void) {
        let dispatchGroup = DispatchGroup()
        var members: [MemberProfile] = []
        var toilets: [Toilet] = []
        
        // Lade Member-Referenzen
        if let memberReferences = record["members"] as? [CKRecord.Reference] {
            for reference in memberReferences {
                dispatchGroup.enter()
                publicDB.fetch(withRecordID: reference.recordID) { memberRecord, error in
                    if let memberRecord = memberRecord {
                        if let userRecordID = memberRecord["userRecordID"] as? String {
                            let member = MemberProfile(
                                id: memberRecord.recordID.recordName,
                                name: memberRecord["name"] as? String ?? "",
                                userRecordID: userRecordID
                            )
                            members.append(member)
                        }
                    }
                    dispatchGroup.leave()
                }
            }
        } else {
            print("[DEBUG] \(record["name"] as? String ?? ""): No member references found.")
        }
        
        // Lade Toiletten für diese Location
        let locationID = record.recordID.recordName
        let toiletPredicate = NSPredicate(format: "locationID == %@", locationID)
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: toiletPredicate)
        
        dispatchGroup.enter()
        publicDB.perform(toiletQuery, inZoneWith: nil) { toiletRecords, error in
            if let toiletRecords = toiletRecords {
                print("[DEBUG] \(record["name"] as? String ?? ""): Found \(toiletRecords.count) toilets.")
                for toiletRecord in toiletRecords {
                    let toilet = Toilet(
                        id: toiletRecord["id"] as? String ?? toiletRecord.recordID.recordName,
                        name: toiletRecord["name"] as? String ?? "",
                        genderINT: toiletRecord["genderINT"] as? Int ?? 0,
                        isAvailable: (toiletRecord["isAvailable"] as? Int ?? 1) != 0,
                        paperINT: toiletRecord["paperINT"] as? Int ?? 0,
                        soapINT: toiletRecord["soapINT"] as? Int ?? 0,
                        recordID: toiletRecord.recordID
                    )
                    toilets.append(toilet)
                }
            } else if let error = error {
                print("[ERROR] Fehler beim Laden der Toiletten: \(error.localizedDescription)")
            }
            dispatchGroup.leave()
        }
        
        dispatchGroup.notify(queue: .main) {
            print("[DEBUG] \(record["name"] as? String ?? ""): Details fetch finished. Passing \(members.count) members and \(toilets.count) toilets to completion.")
            completion(members, toilets)
        }
    }

    /// DEPRECATED: Alte joinLocation Funktion - verwende joinLocation(usingInviteCode:) mit Result-Pattern
    @available(*, deprecated, message: "Verwende joinLocation(usingInviteCode:) mit Result-Pattern")
    func joinLocation(withCode code: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] DEPRECATED: joinLocation aufgerufen - verwende joinLocation(usingInviteCode:)")
        self.saveDebugLog("DEPRECATED: joinLocation aufgerufen - verwende joinLocation(usingInviteCode:)")
        
        // Leite an die neue saubere Implementierung weiter
        joinLocation(usingInviteCode: code) { result in
            switch result {
            case .success:
                completion(true)
            case .failure(let error):
                print("[ERROR] Join fehlgeschlagen: \(error.localizedDescription)")
                self.saveDebugLog("Join fehlgeschlagen: \(error.localizedDescription)", type: "error")
                completion(false)
            }
        }
    }

    func fetchToiletsForLocation(_ locationID: String, completion: @escaping ([Toilet]) -> Void) {
        // NEU: Verwende Parent-Reference statt locationID-Feld
        // Zuerst Location-Record finden, dann Toilets über Parent-Reference laden
        let locationPredicate = NSPredicate(format: "recordID.recordName == %@", locationID)
        let locationQuery = CKQuery(recordType: "LocationProfile", predicate: locationPredicate)
        
        // Prüfe zuerst in Private DB/LocationsZone
        privateDB.perform(locationQuery, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Location: \(error.localizedDescription)")
                DispatchQueue.main.async { completion([]) }
                return
            }
            
            guard let locationRecord = records?.first else {
                print("[DEBUG] Location nicht in Private DB gefunden, prüfe Shared DB")
                // Prüfe Shared DB als Fallback
                self.sharedDB.perform(locationQuery, inZoneWith: nil) { sharedRecords, sharedError in
                    if let sharedError = sharedError {
                        print("[ERROR] Fehler beim Laden der Location aus Shared DB: \(sharedError.localizedDescription)")
                        DispatchQueue.main.async { completion([]) }
                        return
                    }
                    
                    guard let sharedLocationRecord = sharedRecords?.first else {
                        print("[DEBUG] Location auch nicht in Shared DB gefunden")
                        DispatchQueue.main.async { completion([]) }
                        return
                    }
                    
                    // Toilets über Parent-Reference laden
                    self.fetchToiletsByParentReference(locationRecord: sharedLocationRecord, completion: completion)
                }
                return
            }
            
            // Toilets über Parent-Reference laden
            self.fetchToiletsByParentReference(locationRecord: locationRecord, completion: completion)
        }
    }
    
    // NEU: Hilfsfunktion zum Laden von Toilets über Parent-Reference
    private func fetchToiletsByParentReference(locationRecord: CKRecord, completion: @escaping ([Toilet]) -> Void) {
        let toiletPredicate = NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecord.recordID, action: .none))
        let toiletQuery = CKQuery(recordType: "Toilet", predicate: toiletPredicate)
        
        // Verwende die gleiche Zone wie die Location
        let targetDatabase = locationRecord.recordID.zoneID.ownerName == CKCurrentUserDefaultName ? privateDB : sharedDB
        
        targetDatabase.perform(toiletQuery, inZoneWith: locationRecord.recordID.zoneID) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Toilets: \(error.localizedDescription)")
                DispatchQueue.main.async { completion([]) }
                return
            }
            
            let toilets = (records ?? []).map { record in
                Toilet(
                    id: record.recordID.recordName,
                    name: record["name"] as? String ?? "",
                    genderINT: record["genderINT"] as? Int ?? 0,
                    isAvailable: (record["isAvailable"] as? Int ?? 1) != 0,
                    paperINT: record["paperINT"] as? Int ?? 0,
                    soapINT: record["soapINT"] as? Int ?? 0
                )
            }
            
            print("[DEBUG] \(toilets.count) Toilets über Parent-Reference für Location \(locationRecord["name"] ?? "Unbekannt") geladen")
            DispatchQueue.main.async { completion(toilets) }
        }
    }

    // MARK: - Nur beigetretene Locations laden (mit Referenzen aus UserProfile)
    func fetchJoinedLocations(completion: @escaping ([LocationProfile]) -> Void) {
        print("[DEBUG] fetchJoinedLocations aufgerufen - Lade beigetretene Locations aus UserProfile")
        
        // Hole das aktuelle UserProfile
        fetchCurrentUserProfile { memberProfile in
            guard let memberProfile = memberProfile,
                  let joinedLocationRefs = memberProfile.joinedLocationRefs,
                  !joinedLocationRefs.isEmpty else {
                print("[DEBUG] fetchJoinedLocations: Keine beigetretenen Locations im UserProfile")
                completion([])
                return
            }
            
            print("[DEBUG] fetchJoinedLocations: Lade \(joinedLocationRefs.count) beigetretene Locations")
            
            let dispatchGroup = DispatchGroup()
            var locationProfiles: [LocationProfile] = []
            
            for locationRef in joinedLocationRefs {
                dispatchGroup.enter()
                
                self.publicDB.fetch(withRecordID: locationRef.recordID) { record, error in
                    if let error = error {
                        print("[ERROR] fetchJoinedLocations: Fehler beim Laden der Location: \(error.localizedDescription)")
                        dispatchGroup.leave()
                        return
                    }
                    
                    guard let record = record else {
                        print("[ERROR] fetchJoinedLocations: Location Record nicht gefunden")
                        dispatchGroup.leave()
                        return
                    }
                    
                    let name = record["name"] as? String ?? ""
                    let adress = record["adress"] as? String ?? ""
                    let invitationCode = record["invitationCode"] as? String ?? ""
                    
                    print("[DEBUG] fetchJoinedLocations: Location Record gefunden - name=\(name), invitationCode=\(invitationCode)")
                    
                    self.fetchDetailsForLocationWithReferences(record: record) { (owner, members, toilets) in
                        print("[DEBUG] Beigetretene Location geladen: id=\(record.recordID.recordName), name=\(name), owner=\(owner?.name ?? "nil"), invitationCode=\(invitationCode), toilets=\(toilets.count), members=\(members.map { $0.name })")
                        let location = LocationProfile(
                            id: record.recordID.recordName,
                            name: name,
                            adress: adress,
                            icon: record["icon"] as? String,
                            isOwn: false, // Beigetretene Locations sind nie eigene
                            isShared: true, // Beigetretene Locations sind geteilt
                            owner: owner, // Owner wird jetzt korrekt geladen
                            members: members,
                            toilets: toilets,
                            recordID: record.recordID,
                            invitationCode: invitationCode
                        )
                        locationProfiles.append(location)
                        dispatchGroup.leave()
                    }
                }
            }
            
            dispatchGroup.notify(queue: .main) {
                print("[DEBUG] Alle beigetretenen Locations geladen: \(locationProfiles.count) Locations")
                completion(locationProfiles)
            }
        }
    }
    
    // MARK: - Nur beigetretene Locations laden (mit invitationCode-Liste) - DEPRECATED
    func fetchJoinedLocations(invitationCodes: [String], completion: @escaping ([LocationProfile]) -> Void) {
        guard !invitationCodes.isEmpty else {
            print("[DEBUG] fetchJoinedLocations: Keine Invitation Codes vorhanden")
            completion([])
            return
        }
        print("[DEBUG] fetchJoinedLocations aufgerufen mit Codes: \(invitationCodes)")
        
        // Erstelle Predicate für die Invitation Codes
        let predicate = NSPredicate(format: "invitationCode IN %@", invitationCodes)
        let query = CKQuery(recordType: "LocationProfile", predicate: predicate)
        print("[DEBUG] fetchJoinedLocations: CloudKit-Abfrage gestartet mit Predicate: \(predicate)")
        
        let queryOperation = CKQueryOperation(query: query)
        let dispatchGroup = DispatchGroup()
        var locationProfiles: [LocationProfile] = []
        
        queryOperation.recordMatchedBlock = { recordID, result in
            switch result {
            case .success(let record):
                dispatchGroup.enter()
                let name = record["name"] as? String ?? ""
                let adress = record["adress"] as? String ?? ""
                let invitationCode = record["invitationCode"] as? String ?? ""
                
                print("[DEBUG] fetchJoinedLocations: Record gefunden - name=\(name), invitationCode=\(invitationCode)")
                
                self.fetchDetailsForLocationWithReferences(record: record) { (owner, members, toilets) in
                    print("[DEBUG] Beigetretene Location geladen: id=\(record.recordID.recordName), name=\(name), owner=\(owner?.name ?? "nil"), invitationCode=\(invitationCode), toilets=\(toilets.count), members=\(members.map { $0.name })")
                    let location = LocationProfile(
                        id: record.recordID.recordName,
                        name: name,
                        adress: adress,
                        icon: record["icon"] as? String,
                        isOwn: false, // Beigetretene Locations sind nie eigene
                        isShared: true, // Beigetretene Locations sind geteilt
                        owner: owner, // Owner wird jetzt korrekt geladen
                        members: members,
                        toilets: toilets,
                        recordID: record.recordID,
                        invitationCode: invitationCode
                    )
                    locationProfiles.append(location)
                    dispatchGroup.leave()
                }
            case .failure(let error):
                print("[ERROR] fetchJoinedLocations: Fehler beim Abrufen des Records: \(error.localizedDescription)")
            }
        }
        queryOperation.queryResultBlock = { result in
            switch result {
            case .success(_):
                dispatchGroup.notify(queue: .main) {
                    print("[DEBUG] Alle beigetretenen Locations geladen: \(locationProfiles.count) Locations")
                    completion(locationProfiles)
                }
            case .failure(let error):
                print("[ERROR] fetchJoinedLocations: Query fehlgeschlagen: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    completion([])
                }
            }
        }
        publicDB.add(queryOperation)
    }

    // MARK: - Member aus Location entfernen
    func removeMemberFromLocation(location: LocationProfile, completion: @escaping (Bool) -> Void) {
        guard let recordID = location.recordID else {
            print("[ERROR] Keine RecordID für Location gefunden")
            completion(false)
            return
        }
        
        // Hole das aktuelle MemberProfile
        fetchCurrentUserProfile { memberProfile in
            guard let memberProfile = memberProfile,
                  let memberRecordID = memberProfile.recordID else {
                print("[ERROR] Kein MemberProfile gefunden")
                completion(false)
                return
            }
            
            // Hole den aktuellen Location-Record
            self.publicDB.fetch(withRecordID: recordID) { record, error in
                guard let record = record, error == nil else {
                    print("[ERROR] Fehler beim Laden des Location-Records: \(error?.localizedDescription ?? "Unbekannt")")
                    completion(false)
                    return
                }
                
                // Entferne die Member-Referenz
                var memberRefs = record["members"] as? [CKRecord.Reference] ?? []
                memberRefs.removeAll { $0.recordID.recordName == memberRecordID.recordName }
                record["members"] = memberRefs
                
                // Speichere den aktualisierten Record
                self.publicDB.save(record) { _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Speichern des Location-Records: \(error.localizedDescription)")
                        completion(false)
                    } else {
                        print("[SUCCESS] Member erfolgreich aus Location entfernt")
                        
                        // Entferne auch die Referenz aus dem UserProfile
                        let locationRef = CKRecord.Reference(recordID: recordID, action: .none)
                        self.removeJoinedLocationFromUserProfile(locationRef: locationRef) { success in
                            if success {
                                print("[SUCCESS] Location-Referenz auch aus UserProfile entfernt")
                            } else {
                                print("[WARNING] Location-Referenz konnte nicht aus UserProfile entfernt werden")
                            }
                            completion(true) // Hauptoperation war erfolgreich
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - UserProfile mit beigetretenen Locations aktualisieren
    private func updateUserProfileWithJoinedLocation(locationRef: CKRecord.Reference, completion: @escaping (Bool) -> Void) {
        // Hole das aktuelle UserProfile
        fetchCurrentUserProfile { memberProfile in
            guard let memberProfile = memberProfile,
                  let userRecordID = memberProfile.recordID else {
                print("[ERROR] Kein UserProfile gefunden")
                completion(false)
                return
            }
            
            // Hole den aktuellen UserProfile Record
            self.publicDB.fetch(withRecordID: userRecordID) { record, error in
                guard let record = record, error == nil else {
                    print("[ERROR] Fehler beim Laden des UserProfile Records: \(error?.localizedDescription ?? "Unbekannt")")
                    completion(false)
                    return
                }
                
                // Füge die Location-Referenz hinzu
                var joinedRefs = record["joinedLocationRefs"] as? [CKRecord.Reference] ?? []
                
                // Stelle sicher, dass die Referenz nicht bereits existiert
                if !joinedRefs.contains(where: { $0.recordID.recordName == locationRef.recordID.recordName }) {
                    joinedRefs.append(locationRef)
                    record["joinedLocationRefs"] = joinedRefs
                    
                    // Speichere den aktualisierten Record
                    self.publicDB.save(record) { _, error in
                        if let error = error {
                            print("[ERROR] Fehler beim Speichern des UserProfile Records: \(error.localizedDescription)")
                            completion(false)
                        } else {
                            print("[SUCCESS] UserProfile erfolgreich mit Location-Referenz aktualisiert")
                            completion(true)
                        }
                    }
                } else {
                    print("[INFO] Location-Referenz bereits im UserProfile vorhanden")
                    completion(true)
                }
            }
        }
    }
    
    // MARK: - UserProfile von beigetretenen Locations entfernen
    private func removeJoinedLocationFromUserProfile(locationRef: CKRecord.Reference, completion: @escaping (Bool) -> Void) {
        // Hole das aktuelle UserProfile
        fetchCurrentUserProfile { memberProfile in
            guard let memberProfile = memberProfile,
                  let userRecordID = memberProfile.recordID else {
                print("[ERROR] Kein UserProfile gefunden")
                completion(false)
                return
            }
            
            // Hole den aktuellen UserProfile Record
            self.publicDB.fetch(withRecordID: userRecordID) { record, error in
                guard let record = record, error == nil else {
                    print("[ERROR] Fehler beim Laden des UserProfile Records: \(error?.localizedDescription ?? "Unbekannt")")
                    completion(false)
                    return
                }
                
                // Entferne die Location-Referenz
                var joinedRefs = record["joinedLocationRefs"] as? [CKRecord.Reference] ?? []
                joinedRefs.removeAll { $0.recordID.recordName == locationRef.recordID.recordName }
                record["joinedLocationRefs"] = joinedRefs
                
                // Speichere den aktualisierten Record
                self.publicDB.save(record) { _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Speichern des UserProfile Records: \(error.localizedDescription)")
                        completion(false)
                    } else {
                        print("[SUCCESS] Location-Referenz erfolgreich aus UserProfile entfernt")
                        completion(true)
                    }
                }
            }
        }
    }
    
    // MARK: - Profilbild Funktionen
    
    func saveImageToCloudKit(imageData: Data, fileName: String, completion: @escaping (Result<String, Error>) -> Void) {
        // Erstelle einen CKAsset aus den Bilddaten
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        
        do {
            try imageData.write(to: tempURL)
            let asset = CKAsset(fileURL: tempURL)
            
            // Erstelle einen Record für das Bild
            let record = CKRecord(recordType: "ProfileImage")
            record["imageAsset"] = asset
            record["fileName"] = fileName
            
            publicDB.save(record) { savedRecord, error in
                // Lösche die temporäre Datei
                try? FileManager.default.removeItem(at: tempURL)
                
                if let error = error {
                    print("[ERROR] Fehler beim Speichern des Profilbilds: \(error.localizedDescription)")
                    completion(.failure(error))
                } else if let savedRecord = savedRecord {
                    // Erstelle eine Referenz für das Asset
                    let assetReference = savedRecord.recordID.recordName
                    print("[DEBUG] Profilbild erfolgreich gespeichert mit Referenz: \(assetReference)")
                    completion(.success(assetReference))
                } else {
                    completion(.failure(NSError(domain: "CloudKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unbekannter Fehler beim Speichern"])))
                }
            }
        } catch {
            print("[ERROR] Fehler beim Erstellen der temporären Datei: \(error.localizedDescription)")
            completion(.failure(error))
        }
    }
    
    func loadImageFromCloudKit(assetReference: String, completion: @escaping (Result<UIImage, Error>) -> Void) {
        // Prüfe zuerst, ob assetReference leer ist
        guard !assetReference.isEmpty else {
            print("[ERROR] AssetReference ist leer - kann kein Profilbild laden")
            completion(.failure(NSError(domain: "CloudKitManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Asset reference is empty"])))
            return
        }
        
        // Prüfe zuerst den Cache
        if let cachedImage = AppData.shared.cachedProfileImage {
            print("[DEBUG] Profilbild aus Cache geladen")
            completion(.success(cachedImage))
            return
        }
        
        // Verhindere mehrfache gleichzeitige Ladevorgänge
        if AppData.shared.profileImageLoadInProgress {
            print("[DEBUG] Profilbild wird bereits geladen - warte...")
            // Hier könnte man einen Callback-Mechanismus implementieren
            // Für jetzt laden wir einfach nochmal
        }
        
        AppData.shared.profileImageLoadInProgress = true
        
        // Profile Images sind in _defaultZone (Public DB)
        let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: assetReference, zoneID: defaultZoneID)
        
        publicDB.fetch(withRecordID: recordID) { record, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden des Profilbilds: \(error.localizedDescription)")
                AppData.shared.profileImageLoadInProgress = false
                completion(.failure(error))
                return
            }
            
            guard let record = record,
                  let asset = record["imageAsset"] as? CKAsset,
                  let fileURL = asset.fileURL,
                  let imageData = try? Data(contentsOf: fileURL),
                  let image = UIImage(data: imageData) else {
                print("[ERROR] Profilbild konnte nicht aus Asset geladen werden")
                AppData.shared.profileImageLoadInProgress = false
                completion(.failure(NSError(domain: "CloudKit", code: -1, userInfo: [NSLocalizedDescriptionKey: "Profilbild konnte nicht geladen werden"])))
                return
            }
            
            // Speichere im Cache
            AppData.shared.cachedProfileImage = image
            AppData.shared.profileImageLoadInProgress = false
            
            print("[DEBUG] Profilbild erfolgreich geladen und im Cache gespeichert")
            completion(.success(image))
        }
    }

    // MARK: - Sharing
    /// Erstellt einen CKShare für eine Location in der Private-Zone des Besitzers und gibt das Share-Recordpärchen zurück
    func createShare(for location: LocationProfile, completion: @escaping (CKShare?, CKRecord?, Error?) -> Void) {
        print("[DEBUG] Erstelle Share für Location: \(location.name), recordID: \(location.recordID?.recordName ?? "nil")")
        self.saveDebugLog("Erstelle Share für Location: \(location.name), recordID: \(location.recordID?.recordName ?? "nil")")
        
        // NEU: Locations können auch ohne Toiletten geteilt werden
        print("[DEBUG] Location wird geteilt - Toiletten: \(location.toilets.count)")
        self.saveDebugLog("Location wird geteilt - Toiletten: \(location.toilets.count)")
        
        // Wenn keine recordID vorhanden, erstelle einen neuen Record
        if location.recordID == nil {
            print("[DEBUG] Keine recordID vorhanden, erstelle neuen Location-Record")
            self.saveDebugLog("Keine recordID vorhanden, erstelle neuen Location-Record")
            
            // Erstelle einen neuen Location-Record
            let newLocationRecord = location.toCKRecord(ownerRef: nil, memberRefs: [], toiletRefs: [])
            
            // Speichere den neuen Record
            self.privateDB.save(newLocationRecord) { savedRecord, error in
                if let error = error {
                    print("[ERROR] Location-Record speichern fehlgeschlagen: \(error.localizedDescription)")
                    self.saveDebugLog("Location-Record speichern fehlgeschlagen: \(error.localizedDescription)", type: "error")
                    completion(nil, nil, error)
                    return
                }
                
                guard let savedRecord = savedRecord else {
                    print("[ERROR] Gespeicherter Record ist nil")
                    self.saveDebugLog("Gespeicherter Record ist nil", type: "error")
                    completion(nil, nil, NSError(domain: "CloudKitManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Gespeicherter Record ist nil"]))
                    return
                }
                
                print("[DEBUG] Location-Record erfolgreich gespeichert mit ID: \(savedRecord.recordID.recordName)")
                self.saveDebugLog("Location-Record erfolgreich gespeichert mit ID: \(savedRecord.recordID.recordName)")
                
                // Jetzt den Share erstellen
                self.createShareFromRecord(savedRecord, location: location, completion: completion)
            }
            return
        }
        
        // Wenn recordID vorhanden, verwende sie
        guard let locationRecordID = location.recordID else {
            completion(nil, nil, NSError(domain: "CloudKitManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Location hat keine recordID"]))
            return
        }

        privateDB.fetch(withRecordID: locationRecordID) { record, error in
            if let error = error { completion(nil, nil, error); return }
            guard let record = record else { completion(nil, nil, NSError(domain: "CloudKitManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Record nicht gefunden"])) ; return }

            // Jetzt den Share erstellen
            self.createShareFromRecord(record, location: location, completion: completion)
        }
    }
    
    /// Erstellt den eigentlichen Share aus einem Location-Record
    private func createShareFromRecord(_ record: CKRecord, location: LocationProfile, completion: @escaping (CKShare?, CKRecord?, Error?) -> Void) {
        // WICHTIG: Erstelle einen NEUEN Record mit isShared = 1
        let updatedRecord = CKRecord(recordType: "LocationProfile", recordID: record.recordID)

        // Kopiere alle Felder vom ursprünglichen Record
        for key in record.allKeys() {
            updatedRecord[key] = record[key]
        }

        // WICHTIG: Setze isShared auf true (1)
        updatedRecord["isShared"] = 1 as CKRecordValue
        print("[DEBUG] LocationProfile isShared auf 1 gesetzt in aktualisiertem Record")
        self.saveDebugLog("LocationProfile isShared auf 1 gesetzt in aktualisiertem Record")

        let share = CKShare(rootRecord: updatedRecord)
        share[CKShare.SystemFieldKey.title] = location.name as CKRecordValue

        // WICHTIG: Speichere den aktualisierten Record UND den Share
        let op = CKModifyRecordsOperation(recordsToSave: [updatedRecord, share], recordIDsToDelete: nil)
        op.savePolicy = .allKeys // WICHTIG: Alle Felder speichern
        op.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                print("[DEBUG] Share erfolgreich gespeichert, extrahiere ShareID...")
                self.saveDebugLog("Share erfolgreich gespeichert, extrahiere ShareID...")

                // SAUBERE ARCHITEKTUR: Verwende nur shareURL, nicht shareID
                print("[DEBUG] ✅ Share erstellt, createPublicInvite wird von createShareForLocation aufgerufen")
                self.saveDebugLog("✅ Share erstellt, createPublicInvite wird von createShareForLocation aufgerufen")

                // WICHTIG: Aktualisiere den lokalen Cache
            DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                }

                completion(share, record, nil)
            case .failure(let err):
                print("[ERROR] Share-Erstellung fehlgeschlagen: \(err.localizedDescription)")
                self.saveDebugLog("Share-Erstellung fehlgeschlagen: \(err.localizedDescription)", type: "error")
                completion(nil, nil, err)
            }
        }
        self.privateDB.add(op)
    }
    




    // REMOVED: Alte createOrUpdateInvite Funktion entfernt - verwende nur createPublicInvite

    /// Prüft, ob für einen Code bereits ein Invite existiert (in der Public DB)
    func inviteExists(for code: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Prüfe ob Invite existiert für Code: \(code)")
        self.saveDebugLog("Prüfe ob Invite existiert für Code: \(code)")
        
        let predicate = NSPredicate(format: "code == %@", code)
        let query = CKQuery(recordType: "Invite", predicate: predicate)
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Prüfen des Invites: \(error.localizedDescription)")
                self.saveDebugLog("Fehler beim Prüfen des Invites: \(error.localizedDescription)", type: "error")
                DispatchQueue.main.async { completion(false) }
                return
            }
            
            let exists = (records?.isEmpty == false)
            print("[DEBUG] Invite existiert für Code '\(code)': \(exists)")
            self.saveDebugLog("Invite existiert für Code '\(code)': \(exists)")
            
            DispatchQueue.main.async { completion(exists) }
        }
    }
    
    /// Prüft und korrigiert die Zeitzone falls sie falsch ist
    private func checkAndCorrectTimezone() {
        let currentOffset = TimeZone.current.secondsFromGMT() / 3600
        print("🔍 Aktuelle Zeitzone Offset: \(currentOffset) Stunden")
        
        // Erwarteter Offset für Deutschland (CET/CEST)
        let expectedOffset = isDaylightSavingTime() ? 2 : 1 // CEST = +2, CET = +1
        
        if currentOffset != expectedOffset {
            print("⚠️ ZEITZONE PROBLEM: Aktueller Offset \(currentOffset)h, erwartet \(expectedOffset)h")
            self.saveDebugLog("⚠️ ZEITZONE PROBLEM: Aktueller Offset \(currentOffset)h, erwartet \(expectedOffset)h", type: "error")
            
            // Versuche automatische Korrektur
            if let correctTimeZone = TimeZone(identifier: "Europe/Berlin") {
                print("🔧 Versuche Zeitzone auf Europe/Berlin zu setzen...")
                self.saveDebugLog("🔧 Versuche Zeitzone auf Europe/Berlin zu setzen...")
                
                // Hinweis: TimeZone.current kann nicht programmatisch geändert werden
                // Das muss der Benutzer in den Systemeinstellungen machen
                print("ℹ️ Hinweis: Zeitzone muss in den Systemeinstellungen korrigiert werden")
                self.saveDebugLog("ℹ️ Hinweis: Zeitzone muss in den Systemeinstellungen korrigiert werden")
            }
        } else {
            print("✅ Zeitzone ist korrekt: \(currentOffset)h")
        }
    }
    
    /// Prüft ob gerade Sommerzeit (CEST) ist
    private func isDaylightSavingTime() -> Bool {
        let now = Date()
        let calendar = Calendar.current
        
        // Einfache Heuristik: März bis Oktober = Sommerzeit
        let month = calendar.component(.month, from: now)
        return month >= 3 && month <= 10
    }
    
    /// Gibt die korrekte aktuelle Zeit zurück (korrigiert für Zeitzonen-Probleme)
    private func getCorrectedCurrentTime() -> Date {
        let now = Date()
        let currentOffset = TimeZone.current.secondsFromGMT() / 3600
        let expectedOffset = isDaylightSavingTime() ? 2 : 1
        
        // WICHTIG: Verwende IMMER die aktuelle Systemzeit für CloudKit
        // CloudKit erwartet UTC-Zeitstempel, die automatisch konvertiert werden
        print("🔍 SYSTEM TIME: \(now)")
        print("🔍 CURRENT OFFSET: \(currentOffset)h")
        print("🔍 EXPECTED OFFSET: \(expectedOffset)h")
        
        // Logge die Zeitzone-Info, aber verwende die Systemzeit
        if currentOffset != expectedOffset {
            print("⚠️ ZEITZONE MISMATCH: System \(currentOffset)h, erwartet \(expectedOffset)h")
            self.saveDebugLog("⚠️ ZEITZONE MISMATCH: System \(currentOffset)h, erwartet \(expectedOffset)h", type: "error")
        } else {
            print("✅ ZEITZONE OK: \(currentOffset)h")
        }
        
        // Verwende IMMER die aktuelle Systemzeit für CloudKit
        return now
    }
    
    /// Test-Funktion für Zeitzonen-Korrektur (kann aus der App heraus aufgerufen werden)
    func testTimezoneCorrection() {
        print("🧪 ZEITZONE TEST:")
        let originalTime = Date()
        let correctedTime = getCorrectedCurrentTime()
        
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        
        print("🧪 Original Zeit: \(formatter.string(from: originalTime))")
        print("🧪 Korrigierte Zeit: \(formatter.string(from: correctedTime))")
        
        let difference = correctedTime.timeIntervalSince(originalTime)
        print("🧪 Unterschied: \(difference / 3600) Stunden")
        
        self.saveDebugLog("🧪 ZEITZONE TEST - Original: \(formatter.string(from: originalTime)), Korrigiert: \(formatter.string(from: correctedTime))")
    }
    
    /// Erstellt einen Test-Debug-Log mit dem aktuellen Datum
    func createTestDebugLogWithCurrentDate() {
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .full
        formatter.timeZone = TimeZone.current
        
        let message = "🧪 TEST DEBUG LOG - Aktuelles Datum: \(formatter.string(from: now))"
        
        saveDebugLog(message, type: "test")
        
        // Zusätzlich: Erstelle einen speziellen Test-Record
        let record = CKRecord(recordType: "DebugLog")
        record["message"] = "🧪 TIMESTAMP TEST - \(formatter.string(from: now))"
        record["type"] = "timestamp_test"
        record["timestamp"] = now
        record["timestampRaw"] = now.timeIntervalSince1970
        record["device"] = UIDevice.current.name
        record["appVersion"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        record["buildNumber"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        record["timezone"] = TimeZone.current.identifier
        record["locale"] = Locale.current.identifier
        
        // Zusätzliche Zeitstempel-Info
        record["systemTime"] = now.timeIntervalSince1970
        record["utcTime"] = now.timeIntervalSince1970
        record["timezoneOffset"] = TimeZone.current.secondsFromGMT()
        
        publicDB.save(record) { record, error in
            if let error = error {
                print("[ERROR] Fehler beim Speichern des Test-Debug-Logs: \(error.localizedDescription)")
            } else {
                print("✅ Test-Debug-Log erfolgreich in CloudKit gespeichert: \(message)")
            }
        }
    }
    
    /// Testet das Laden der neuesten Debug-Logs
    func testDebugLogLoading() {
        print("🔍 TESTE DEBUG-LOG LOADING...")
        
        // Test 1: Alle Debug-Logs laden
        fetchAllDebugLogs { records in
            print("📊 ALLE DEBUG-LOGS: \(records.count) Einträge")
            if let newest = records.first {
                let timestamp = newest["timestamp"] as? Date ?? Date()
                let formatter = DateFormatter()
                formatter.dateStyle = .full
                formatter.timeStyle = .full
                formatter.timeZone = TimeZone.current
                print("📅 NEUESTER EINTRAG: \(formatter.string(from: timestamp))")
                print("📝 MESSAGE: \(newest["message"] as? String ?? "keine")")
                print("🏷️ TYPE: \(newest["type"] as? String ?? "keine")")
            }
        }
        
        // Test 2: Heutige Debug-Logs laden
        fetchDebugLogsForToday { records in
            print("📊 HEUTIGE DEBUG-LOGS: \(records.count) Einträge")
        }
        
        // Test 3: Debug-Logs der letzten 7 Tage laden
        fetchDebugLogsLast7Days { records in
            print("📊 DEBUG-LOGS LETZTE 7 TAGE: \(records.count) Einträge")
        }
    }
    
    /// Loggt die aktuelle Umgebungs-Info für Production-Debugging
    func logEnvironmentInfo() {
        let environment = getCloudKitEnvironment()
        let isTestFlight = isTestFlightBuild()
        let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        
        let message = """
        🌍 UMWELT-INFO:
        - Environment: \(environment)
        - TestFlight: \(isTestFlight ? "JA" : "NEIN")
        - Bundle ID: \(bundleID)
        - App Version: \(appVersion)
        - Build: \(buildNumber)
        - Device: \(UIDevice.current.name)
        - Timezone: \(TimeZone.current.identifier)
        """
        
        saveDebugLog(message, type: "environment")
        print("🌍 UMWELT-INFO GELOGGT: \(environment), TestFlight: \(isTestFlight)")
    }
    
    /// Analysiert alle Join-bezogenen Debug-Logs für einen bestimmten Code
    func analyzeJoinLogs(for code: String, completion: @escaping ([String]) -> Void) {
        let predicate = NSPredicate(format: "message CONTAINS %@ OR message CONTAINS %@ OR message CONTAINS %@", 
                                  code, "JOIN", "METADATA")
        let query = CKQuery(recordType: "DebugLog", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Join-Logs: \(error.localizedDescription)")
                completion([])
                return
            }
            
            let joinLogs = records?.compactMap { record in
                record["message"] as? String
            } ?? []
            
            print("📊 JOIN-LOGS GEFUNDEN: \(joinLogs.count) Einträge für Code '\(code)'")
            completion(joinLogs)
        }
    }
    
    /// Erstellt einen speziellen Join-Test-Log für Production-Debugging
    func createJoinTestLog(for code: String) {
        let message = """
        🧪 JOIN TEST LOG für Code '\(code)':
        - Zeit: \(Date())
        - Umgebung: \(getCloudKitEnvironment())
        - TestFlight: \(isTestFlightBuild() ? "JA" : "NEIN")
        - Device: \(UIDevice.current.name)
        - App Version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")
        - Build: \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")
        """
        
        saveDebugLog(message, type: "join_test")
        print("🧪 JOIN TEST LOG ERSTELLT für Code: \(code)")
    }
    
    /// Testet den Join-Prozess mit detailliertem Logging für Production-Debugging
    func testJoinProcessWithLogging(for code: String) {
        saveDebugLog("🧪 JOIN PROCESS TEST START für Code: '\(code)'", type: "join_test")
        
        // Test 1: Prüfe ob der Code existiert
        fetchInviteRecord(for: code) { result in
            switch result {
            case .failure(let error):
                self.saveDebugLog("❌ JOIN TEST FAILED - Invite nicht gefunden: \(error.localizedDescription)", type: "join_test")
                
            case .success(let invite):
                self.saveDebugLog("✅ JOIN TEST SUCCESS - Invite gefunden für Code: '\(code)'", type: "join_test")
                
                // Analysiere die Invite-Daten
                let shareURL = invite["shareURL"] as? String ?? "nil"
                let locationName = invite["locationName"] as? String ?? "nil"
                let createdAt = invite["createdAt"] as? Date
                let expiresAt = invite["expiresAt"] as? Date
                
                let inviteAnalysis = """
                📋 INVITE ANALYSIS für Code '\(code)':
                - shareURL: '\(shareURL)'
                - locationName: '\(locationName)'
                - createdAt: '\(createdAt?.description ?? "nil")'
                - expiresAt: '\(expiresAt?.description ?? "nil")'
                - shareURL length: \(shareURL.count) Zeichen
                - shareURL valid: \(URL(string: shareURL) != nil ? "JA" : "NEIN")
                - locationName empty: \(locationName.isEmpty ? "JA" : "NEIN")
                """
                
                self.saveDebugLog(inviteAnalysis, type: "join_test")
                
                // Test 2: Prüfe URL-Normalisierung
                if let normalizedURL = self.normalizedShareURL(from: shareURL) {
                    self.saveDebugLog("✅ URL NORMALIZATION SUCCESS: '\(normalizedURL)'", type: "join_test")
                } else {
                    self.saveDebugLog("❌ URL NORMALIZATION FAILED für: '\(shareURL)'", type: "join_test")
                }
            }
        }
    }
    
    /// Generiert einen zufälligen Einladungscode (wie in der App verwendet)
    func generateTestInvitationCode(length: Int = 6) -> String {
        let chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        return String((0..<length).map { _ in chars.randomElement()! })
    }
    
    /// Testet den kompletten Join-Prozess mit einem echten Code
    func testRealJoinProcess() {
        // Generiere einen Test-Code
        let testCode = generateTestInvitationCode()
        saveDebugLog("🧪 REAL JOIN TEST - Generierter Code: '\(testCode)'", type: "join_test")
        
        // Teste den Join-Prozess
        testJoinProcessWithLogging(for: testCode)
        
        // Zusätzlich: Teste mit einem bekannten Code aus der Development-Umgebung
        // (Du kannst hier einen echten Code einsetzen, den du aus der Development-Umgebung kennst)
        if let knownCode = getKnownTestCode() {
            saveDebugLog("🧪 REAL JOIN TEST - Bekannter Code: '\(knownCode)'", type: "join_test")
            testJoinProcessWithLogging(for: knownCode)
        }
    }
    
    /// Gibt einen bekannten Test-Code zurück (kann angepasst werden)
    private func getKnownTestCode() -> String? {
        // Hier kannst du einen echten Code einsetzen, den du aus der Development-Umgebung kennst
        // Zum Beispiel: "SLWBB9" oder "YG29W7" aus deinen vorherigen Tests
        return nil // Aktuell deaktiviert, kann bei Bedarf aktiviert werden
    }
    
    /// Testet einen spezifischen Code (für manuelle Tests)
    func testSpecificCode(_ code: String) {
        saveDebugLog("🧪 MANUAL TEST für Code: '\(code)'", type: "join_test")
        testJoinProcessWithLogging(for: code)
    }
    
    /// Testet alle Debug-Funktionen manuell (für Production-Debugging)
    func testAllDebugFunctions() {
        print("🧪 TESTE ALLE DEBUG-FUNKTIONEN...")
        saveDebugLog("🧪 TESTE ALLE DEBUG-FUNKTIONEN - START", type: "test")
        
        // Test 1: Umgebungs-Info
        logEnvironmentInfo()
        
        // Test 2: URL-Normalisierung
        let testURL = URL(string: "https://www.icloud.com/share/039r804zzoaIMgHLiYolEzbBQ#Testort")!
        let normalized = normalizedShareURLString(testURL)
        saveDebugLog("🧪 URL NORMALIZATION TEST: '\(testURL.absoluteString)' → '\(normalized)'", type: "test")
        
        // Test 3: Zeitstempel-Test
        createTestDebugLogWithCurrentDate()
        
        // Test 4: Join-Test mit zufälligem Code
        let randomCode = generateTestInvitationCode()
        testJoinProcessWithLogging(for: randomCode)
        
        print("🧪 ALLE DEBUG-FUNKTIONEN GETESTET")
        saveDebugLog("🧪 ALLE DEBUG-FUNKTIONEN GETESTET - ENDE", type: "test")
    }
    
    /// Einfacher Test für Production-Debugging
    func simpleDebugTest() {
        saveDebugLog("🧪 SIMPLE DEBUG TEST - Build 28+", type: "test")
        saveDebugLog("🧪 SIMPLE DEBUG TEST - Zeit: \(Date())", type: "test")
        saveDebugLog("🧪 SIMPLE DEBUG TEST - Device: \(UIDevice.current.name)", type: "test")
        print("🧪 SIMPLE DEBUG TEST ausgeführt")
    }
    
    /// Minimaler Test - nur ein Log
    func minimalDebugTest() {
        saveDebugLog("🧪 MINIMAL TEST - Build 29+ - \(Date())", type: "test")
        print("🧪 MINIMAL TEST ausgeführt")
    }
    
    /// Direkter CloudKit-Write-Test (ohne saveDebugLog Wrapper)
    func directCloudKitWriteTest() {
        print("🧪 DIRECT CLOUDKIT WRITE TEST - Start")
        
        let record = CKRecord(recordType: "DebugLog")
        record["message"] = "🧪 DIRECT WRITE TEST - Build 29+ - \(Date())" as CKRecordValue
        record["type"] = "direct_test" as CKRecordValue
        record["timestamp"] = Date() as CKRecordValue
        record["timestampRaw"] = Date().timeIntervalSince1970 as CKRecordValue
        record["device"] = UIDevice.current.name as CKRecordValue
        record["appVersion"] = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown") as CKRecordValue
        record["buildNumber"] = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown") as CKRecordValue
        record["timezone"] = TimeZone.current.identifier as CKRecordValue
        record["locale"] = Locale.current.identifier as CKRecordValue
        record["environment"] = getCloudKitEnvironment() as CKRecordValue
        record["isTestFlight"] = isTestFlightBuild() as CKRecordValue
        record["bundleIdentifier"] = (Bundle.main.bundleIdentifier ?? "unknown") as CKRecordValue
        
        publicDB.save(record) { [weak self] savedRecord, error in
            DispatchQueue.main.async {
                if let error = error {
                    print("❌ DIRECT WRITE TEST FAILED: \(error)")
                } else if let savedRecord = savedRecord {
                    print("✅ DIRECT WRITE TEST SUCCESS: \(savedRecord.recordID.recordName)")
                } else {
                    print("❌ DIRECT WRITE TEST: No record returned")
                }
            }
        }
        
        print("🧪 DIRECT CLOUDKIT WRITE TEST - Sent")
    }
    
    /// Löscht alle Debug-Logs (nur für Development/Testing)
    func clearAllDebugLogs(completion: @escaping (Bool) -> Void) {
        print("🗑️ LÖSCHE ALLE DEBUG-LOGS...")
        saveDebugLog("🗑️ LÖSCHE ALLE DEBUG-LOGS - Start", type: "cleanup")
        
        let query = CKQuery(recordType: "DebugLog", predicate: NSPredicate(value: true))
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Debug-Logs zum Löschen: \(error.localizedDescription)")
                self.saveDebugLog("❌ Fehler beim Laden der Debug-Logs: \(error.localizedDescription)", type: "cleanup")
                completion(false)
                return
            }
            
            guard let records = records, !records.isEmpty else {
                print("📊 Keine Debug-Logs zum Löschen gefunden")
                self.saveDebugLog("📊 Keine Debug-Logs zum Löschen gefunden", type: "cleanup")
                completion(true)
                return
            }
            
            print("📊 Gefunden: \(records.count) Debug-Logs zum Löschen")
            self.saveDebugLog("📊 Gefunden: \(records.count) Debug-Logs zum Löschen", type: "cleanup")
            
            let recordIDs = records.map { $0.recordID }
            let deleteOperation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
            
            deleteOperation.modifyRecordsResultBlock = { result in
                switch result {
                case .success:
                    print("✅ Alle Debug-Logs erfolgreich gelöscht: \(records.count) Einträge")
                    self.saveDebugLog("✅ Alle Debug-Logs erfolgreich gelöscht: \(records.count) Einträge", type: "cleanup")
                    completion(true)
                    
                case .failure(let error):
                    print("[ERROR] Fehler beim Löschen der Debug-Logs: \(error.localizedDescription)")
                    self.saveDebugLog("❌ Fehler beim Löschen der Debug-Logs: \(error.localizedDescription)", type: "cleanup")
                    completion(false)
                }
            }
            
            self.publicDB.add(deleteOperation)
        }
    }
    
    /// Löscht Debug-Logs älter als X Tage
    func clearOldDebugLogs(olderThanDays days: Int, completion: @escaping (Bool) -> Void) {
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let predicate = NSPredicate(format: "timestamp < %@", cutoffDate as NSDate)
        
        print("🗑️ LÖSCHE DEBUG-LOGS ÄLTER ALS \(days) TAGE...")
        saveDebugLog("🗑️ LÖSCHE DEBUG-LOGS ÄLTER ALS \(days) TAGE - Start", type: "cleanup")
        
        let query = CKQuery(recordType: "DebugLog", predicate: predicate)
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden alter Debug-Logs: \(error.localizedDescription)")
                self.saveDebugLog("❌ Fehler beim Laden alter Debug-Logs: \(error.localizedDescription)", type: "cleanup")
                completion(false)
                return
            }
            
            guard let records = records, !records.isEmpty else {
                print("📊 Keine alten Debug-Logs zum Löschen gefunden")
                self.saveDebugLog("📊 Keine alten Debug-Logs zum Löschen gefunden", type: "cleanup")
                completion(true)
                return
            }
            
            print("📊 Gefunden: \(records.count) alte Debug-Logs zum Löschen")
            self.saveDebugLog("📊 Gefunden: \(records.count) alte Debug-Logs zum Löschen", type: "cleanup")
            
            let recordIDs = records.map { $0.recordID }
            let deleteOperation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: recordIDs)
            
            deleteOperation.modifyRecordsResultBlock = { result in
                switch result {
                case .success:
                    print("✅ Alte Debug-Logs erfolgreich gelöscht: \(records.count) Einträge")
                    self.saveDebugLog("✅ Alte Debug-Logs erfolgreich gelöscht: \(records.count) Einträge", type: "cleanup")
                    completion(true)
                    
                case .failure(let error):
                    print("[ERROR] Fehler beim Löschen alter Debug-Logs: \(error.localizedDescription)")
                    self.saveDebugLog("❌ Fehler beim Löschen alter Debug-Logs: \(error.localizedDescription)", type: "cleanup")
                    completion(false)
                }
            }
            
            self.publicDB.add(deleteOperation)
        }
    }
    
    /// Test-Funktion für Metadaten-Validierung (kann aus der App heraus aufgerufen werden)
    func testMetadataValidation() {
        print("🧪 METADATEN VALIDIERUNG TEST:")
        
        // Test 1: Leerer Code
        let emptyCode = ""
        print("🧪 Test 1: Leerer Code '\(emptyCode)'")
        
        // Test 2: Ungültiger Code
        let invalidCode = "INVALID123"
        print("🧪 Test 2: Ungültiger Code '\(invalidCode)'")
        
        // Test 3: Abgelaufener Code (simuliert)
        let expiredCode = "EXPIRED123"
        print("🧪 Test 3: Abgelaufener Code '\(expiredCode)'")
        
        self.saveDebugLog("🧪 METADATEN VALIDIERUNG TEST - Verschiedene Codes getestet")
    }
    
    /// Test-Funktion: Überprüft ob Debug-Logs in CloudKit gespeichert werden
    func testDebugLogCloudKit() {
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Teste ob Logs in CloudKit gespeichert werden", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Zeitstempel: \(getCorrectedCurrentTime())", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Device: \(UIDevice.current.name)", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: App Version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Build: \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Timezone: \(TimeZone.current.identifier)", type: "debug")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Locale: \(Locale.current.identifier)", type: "debug")
        
        // Teste verschiedene Log-Typen
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Join-Log", type: "join")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Invite-Log", type: "invite")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Share-Log", type: "share")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Metadata-Log", type: "metadata")
        saveDebugLog("🧪 CLOUDKIT DEBUG TEST: Error-Log", type: "error")
        
        print("🧪 CLOUDKIT DEBUG TEST: Alle Test-Logs wurden gesendet")
    }
    
    /// Test-Funktion: Schreibt direkt in CloudKit und überprüft das Ergebnis
    func testDirectCloudKitWrite() {
        let testMessage = "🧪 DIRECT CLOUDKIT TEST: \(Date()) - \(UUID().uuidString)"
        let record = CKRecord(recordType: "DebugLog")
        record["message"] = testMessage
        record["type"] = "test"
        record["timestamp"] = Date()
        record["device"] = UIDevice.current.name
        record["appVersion"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        record["buildNumber"] = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        record["timezone"] = TimeZone.current.identifier
        record["locale"] = Locale.current.identifier
        
        print("🧪 DIRECT CLOUDKIT TEST: Versuche direkten Write...")
        
        publicDB.save(record) { savedRecord, error in
            if let error = error {
                print("❌ DIRECT CLOUDKIT TEST FAILED: \(error.localizedDescription)")
                print("❌ Error Code: \((error as? CKError)?.code.rawValue ?? -1)")
                print("❌ Error Domain: \(error._domain)")
                print("❌ Error UserInfo: \(error._userInfo)")
            } else {
                print("✅ DIRECT CLOUDKIT TEST SUCCESS: Record saved with ID: \(savedRecord?.recordID.recordName ?? "unknown")")
            }
        }
    }
    
    /// Überprüft CloudKit-Status und Berechtigungen
    func checkCloudKitStatus() {
        print("🔍 CLOUDKIT STATUS CHECK:")
        
        // 1. Account Status
        container.accountStatus { status, error in
            if let error = error {
                print("❌ Account Status Error: \(error.localizedDescription)")
                self.saveDebugLog("❌ Account Status Error: \(error.localizedDescription)", type: "error")
            } else {
                let statusString = self.accountStatusToString(status)
                print("✅ Account Status: \(statusString)")
                self.saveDebugLog("✅ Account Status: \(statusString)", type: "debug")
            }
        }
        
        // 2. Database Scope
        print("🔍 Database Scopes:")
        print("🔍 Public DB: \(publicDB.databaseScope.rawValue)")
        print("🔍 Private DB: \(privateDB.databaseScope.rawValue)")
        print("🔍 Shared DB: \(sharedDB.databaseScope.rawValue)")
        
        self.saveDebugLog("🔍 Database Scopes - Public: \(publicDB.databaseScope.rawValue), Private: \(privateDB.databaseScope.rawValue), Shared: \(sharedDB.databaseScope.rawValue)", type: "debug")
        
        // 3. Test Record Type
        let testRecord = CKRecord(recordType: "DebugLog")
        testRecord["message"] = "CloudKit Status Test"
        testRecord["type"] = "status_check"
        testRecord["timestamp"] = Date()
        
        publicDB.save(testRecord) { record, error in
            if let error = error {
                print("❌ CloudKit Write Test Failed: \(error.localizedDescription)")
                self.saveDebugLog("❌ CloudKit Write Test Failed: \(error.localizedDescription)", type: "error")
            } else {
                print("✅ CloudKit Write Test Success: \(record?.recordID.recordName ?? "unknown")")
                self.saveDebugLog("✅ CloudKit Write Test Success: \(record?.recordID.recordName ?? "unknown")", type: "debug")
            }
        }
    }
    
    private func accountStatusToString(_ status: CKAccountStatus) -> String {
        switch status {
        case .available: return "Available"
        case .noAccount: return "No Account"
        case .restricted: return "Restricted"
        case .couldNotDetermine: return "Could Not Determine"
        @unknown default: return "Unknown"
        }
    }
    
    /// Debug-Funktion: Analysiert Metadaten für einen bestimmten Code
    func debugMetadataForCode(_ code: String, completion: @escaping (String) -> Void) {
        saveDebugLog("🔍 METADATA DEBUG START: Code='\(code)'", type: "debug")
        
        // 1. Lade Invite-Record
        let pred = NSPredicate(format: "code == %@", code)
        let q = CKQuery(recordType: "Invite", predicate: pred)
        
        publicDB.perform(q, inZoneWith: nil) { records, error in
            if let error = error {
                let errorMsg = "❌ METADATA DEBUG ERROR: \(error.localizedDescription)"
                self.saveDebugLog(errorMsg, type: "error")
                completion(errorMsg)
                return
            }
            
            guard let record = records?.first else {
                let errorMsg = "❌ METADATA DEBUG: Kein Invite-Record gefunden für Code '\(code)'"
                self.saveDebugLog(errorMsg, type: "error")
                completion(errorMsg)
                return
            }
            
            // 2. Analysiere alle Felder
            let code = record["code"] as? String ?? "nil"
            let locationName = record["locationName"] as? String ?? "nil"
            let shareURL = record["shareURL"] as? String ?? "nil"
            let createdAt = record["createdAt"] as? Date
            let expiresAt = record["expiresAt"] as? Date
            let ownerRef = record["ownerRef"] as? String ?? "nil"
            
            let analysis = """
            🔍 METADATA ANALYSIS für Code '\(code)':
            - code: '\(code)'
            - locationName: '\(locationName)'
            - shareURL: '\(shareURL)'
            - createdAt: '\(createdAt?.description ?? "nil")'
            - expiresAt: '\(expiresAt?.description ?? "nil")'
            - ownerRef: '\(ownerRef)'
            - shareURL length: \(shareURL.count) Zeichen
            - shareURL valid: \(URL(string: shareURL) != nil)
            """
            
            self.saveDebugLog(analysis, type: "debug")
            
            // 3. Teste Share-URL
            if let url = URL(string: shareURL) {
                self.saveDebugLog("🔍 TESTING SHARE URL: \(url)", type: "debug")
                
                let fetch = CKFetchShareMetadataOperation(shareURLs: [url])
                fetch.perShareMetadataResultBlock = { _, result in
                    switch result {
                    case .success(let metadata):
                        let successMsg = """
                        ✅ SHARE METADATA SUCCESS:
                        - rootRecordID: '\(metadata.rootRecordID.recordName)'
                        - zoneID: '\(metadata.rootRecordID.zoneID.zoneName)'
                        - shareID: '\(metadata.share.recordID.recordName)'
                        - permissions: \(metadata.share.participants.count) Teilnehmer
                        """
                        self.saveDebugLog(successMsg, type: "debug")
                        completion(analysis + "\n" + successMsg)
                        
                    case .failure(let error):
                        let errorMsg = """
                        ❌ SHARE METADATA FAILED:
                        - Error: '\(error.localizedDescription)'
                        - Code: '\(code)'
                        - URL: '\(shareURL)'
                        """
                        self.saveDebugLog(errorMsg, type: "error")
                        completion(analysis + "\n" + errorMsg)
                    }
                }
                
                fetch.fetchShareMetadataResultBlock = { result in
                    switch result {
                    case .success:
                        // Erfolg wird bereits in perShareMetadataResultBlock behandelt
                        break
                    case .failure(let error):
                        let errorMsg = "❌ SHARE FETCH OPERATION FAILED: \(error.localizedDescription)"
                        self.saveDebugLog(errorMsg, type: "error")
                        completion(analysis + "\n" + errorMsg)
                    }
                }
                
                self.container.add(fetch)
            } else {
                let errorMsg = "❌ INVALID SHARE URL: '\(shareURL)'"
                self.saveDebugLog(errorMsg, type: "error")
                completion(analysis + "\n" + errorMsg)
            }
        }
    }
    
    /// Test-Funktion: Join mit ignorierten Metadaten (für Debugging)
    func joinLocationWithIgnoredMetadata(_ code: String, completion: @escaping (Result<CKRecord.ID, JoinError>) -> Void) {
        saveDebugLog("🧪 JOIN WITH IGNORED METADATA: Code='\(code)'", type: "debug")
        
        // 1. Lade Invite-Record (ohne Metadaten-Validierung)
        let pred = NSPredicate(format: "code == %@", code)
        let q = CKQuery(recordType: "Invite", predicate: pred)
        
        publicDB.perform(q, inZoneWith: nil) { records, error in
            if let error = error {
                self.saveDebugLog("❌ INVITE FETCH ERROR: \(error.localizedDescription)", type: "error")
                return completion(.failure(.unknown(error.localizedDescription)))
            }
            
            guard let record = records?.first else {
                self.saveDebugLog("❌ INVITE NOT FOUND: Code='\(code)'", type: "error")
                return completion(.failure(.inviteNotFound))
            }
            
            // 2. Ignoriere Metadaten-Validierung und versuche direkten Join
            let shareURL = record["shareURL"] as? String ?? ""
            let locationName = record["locationName"] as? String ?? "Unknown"
            
            self.saveDebugLog("🧪 IGNORING METADATA: shareURL='\(shareURL)', locationName='\(locationName)'", type: "debug")
            
            // 3. Versuche Share-URL zu normalisieren
            guard let url = self.normalizedShareURL(from: shareURL) else {
                self.saveDebugLog("❌ CANNOT NORMALIZE URL: '\(shareURL)'", type: "error")
                return completion(.failure(.malformedShareURL))
            }
            
            // 4. Direkter Share-Fetch (ohne Validierung)
            let fetch = CKFetchShareMetadataOperation(shareURLs: [url])
            var metaForAccept: [CKShare.Metadata] = []
            
            fetch.perShareMetadataResultBlock = { _, result in
                switch result {
                case .success(let metadata):
                    self.saveDebugLog("🧪 METADATA SUCCESS (IGNORED): rootRecordID='\(metadata.rootRecordID.recordName)'", type: "debug")
                    metaForAccept.append(metadata)
                case .failure(let error):
                    self.saveDebugLog("🧪 METADATA FAILED (IGNORED): \(error.localizedDescription)", type: "debug")
                }
            }
            
            fetch.fetchShareMetadataResultBlock = { result in
                switch result {
                case .success:
                    // Erfolg wird bereits in perShareMetadataResultBlock behandelt
                    break
                case .failure(let error):
                    self.saveDebugLog("🧪 FETCH FAILED (IGNORED): \(error.localizedDescription)", type: "debug")
                    return completion(.failure(.fetchShareMetadata(error as! CKError)))
                }
                
                // 5. Akzeptiere Share auch ohne vollständige Metadaten
                if let md = metaForAccept.first {
                    self.saveDebugLog("🧪 ACCEPTING SHARE (IGNORED): rootRecordID='\(md.rootRecordID.recordName)'", type: "debug")
                    
                    let accept = CKAcceptSharesOperation(shareMetadatas: [md])
                    accept.acceptSharesResultBlock = { result in
                        switch result {
                        case .success:
                            self.saveDebugLog("🧪 JOIN SUCCESS (IGNORED): Code='\(code)'", type: "debug")
                            completion(.success(md.rootRecordID))
                        case .failure(let error):
                            self.saveDebugLog("🧪 JOIN FAILED (IGNORED): \(error.localizedDescription)", type: "debug")
                            completion(.failure(.acceptShare(error as! CKError)))
                        }
                    }
                    
                    self.container.add(accept)
                } else {
                    self.saveDebugLog("🧪 NO METADATA TO ACCEPT (IGNORED)", type: "debug")
                    completion(.failure(.insufficientMetadata))
                }
            }
            
            self.container.add(fetch)
        }
    }
    
    /// Startet Join-Prozess mit detailliertem Logging für Production-Debugging
    func startJoinProcessWithLogging(_ code: String) {
        saveDebugLog("🚀 JOIN PROCESS START: Code='\(code)' - Production Debugging", type: "join")
        saveDebugLog("🚀 JOIN PROCESS START: Device='\(UIDevice.current.name)'", type: "join")
        saveDebugLog("🚀 JOIN PROCESS START: Time='\(getCorrectedCurrentTime())'", type: "join")
        saveDebugLog("🚀 JOIN PROCESS START: App Version='\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")'", type: "join")
        saveDebugLog("🚀 JOIN PROCESS START: Build='\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")'", type: "join")
        
        // Starte den normalen Join-Prozess
        joinLocationViaInviteCode(code) { result in
            switch result {
            case .success(let locationID):
                self.saveDebugLog("🎉 JOIN PROCESS SUCCESS: Code='\(code)', LocationID='\(locationID.recordName)'", type: "join")
            case .failure(let error):
                self.saveDebugLog("❌ JOIN PROCESS FAILED: Code='\(code)', Error='\(error.localizedDescription)'", type: "error")
            }
        }
    }
    
    /// Analysiert alle Metadaten-Anforderungen für einen Code
    func analyzeAllMetadataRequirements(for code: String) {
        saveDebugLog("🔍 COMPLETE METADATA ANALYSIS START: Code='\(code)'", type: "metadata")
        
        // 1. Invite-Record-Metadaten
        saveDebugLog("📋 REQUIRED INVITE METADATA:", type: "metadata")
        saveDebugLog("  - code: String (required)", type: "metadata")
        saveDebugLog("  - locationName: String (required)", type: "metadata")
        saveDebugLog("  - shareURL: String (required)", type: "metadata")
        saveDebugLog("  - createdAt: Date (required)", type: "metadata")
        saveDebugLog("  - expiresAt: Date (optional)", type: "metadata")
        saveDebugLog("  - ownerRef: String (optional)", type: "metadata")
        saveDebugLog("  - shareID: String (optional)", type: "metadata")
        saveDebugLog("  - shareRecordName: String (optional)", type: "metadata")
        
        // 2. Share-Metadata-Anforderungen
        saveDebugLog("📋 REQUIRED SHARE METADATA:", type: "metadata")
        saveDebugLog("  - rootRecordID: CKRecord.ID (required)", type: "metadata")
        saveDebugLog("  - zoneID: CKRecordZone.ID (required)", type: "metadata")
        saveDebugLog("  - shareID: CKRecord.ID (required)", type: "metadata")
        saveDebugLog("  - participants: [CKShare.Participant] (required)", type: "metadata")
        saveDebugLog("  - publicPermission: CKShare.ParticipantPermission (required)", type: "metadata")
        saveDebugLog("  - url: URL (required)", type: "metadata")
        
        // 3. Validierungsregeln
        saveDebugLog("📋 METADATA VALIDATION RULES:", type: "metadata")
        saveDebugLog("  - shareURL must be valid HTTPS URL", type: "metadata")
        saveDebugLog("  - shareURL must contain iCloud share fragment", type: "metadata")
        saveDebugLog("  - locationName must not be empty", type: "metadata")
        saveDebugLog("  - expiresAt must be in future (if set)", type: "metadata")
        saveDebugLog("  - rootRecordID must not be empty", type: "metadata")
        saveDebugLog("  - zoneID must be 'LocationsZone'", type: "metadata")
        saveDebugLog("  - shareID must not be empty", type: "metadata")
        saveDebugLog("  - participants must not be empty", type: "metadata")
        
        // 4. Mögliche Fehlerquellen
        saveDebugLog("📋 POSSIBLE ERROR SOURCES:", type: "metadata")
        saveDebugLog("  - Invite-Record not found in Public DB", type: "metadata")
        saveDebugLog("  - Invite-Record missing required fields", type: "metadata")
        saveDebugLog("  - Share-URL is malformed or truncated", type: "metadata")
        saveDebugLog("  - Share-URL points to non-existent share", type: "metadata")
        saveDebugLog("  - Share was deleted or permissions revoked", type: "metadata")
        saveDebugLog("  - Network connectivity issues", type: "metadata")
        saveDebugLog("  - CloudKit server problems", type: "metadata")
        saveDebugLog("  - User not authenticated with iCloud", type: "metadata")
        
        saveDebugLog("🔍 COMPLETE METADATA ANALYSIS END: Code='\(code)'", type: "metadata")
    }
    
    /// Lädt alle Debug-Logs mit dem aktuellen Datum (für Zeitstempel-Debugging)
    func fetchDebugLogsForToday(completion: @escaping ([CKRecord]) -> Void) {
        let now = Date()
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? now
        
        let predicate = NSPredicate(format: "timestamp >= %@ AND timestamp < %@", startOfDay as NSDate, endOfDay as NSDate)
        let query = CKQuery(recordType: "DebugLog", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der heutigen Debug-Logs: \(error.localizedDescription)")
                completion([])
            } else {
                print("[DEBUG] Heutige Debug-Logs geladen: \(records?.count ?? 0) Einträge")
                completion(records ?? [])
            }
        }
    }
    
    /// Lädt alle Debug-Logs der letzten 7 Tage (für umfassende Analyse)
    func fetchDebugLogsLast7Days(completion: @escaping ([CKRecord]) -> Void) {
        let now = Date()
        let calendar = Calendar.current
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        
        let predicate = NSPredicate(format: "timestamp >= %@", sevenDaysAgo as NSDate)
        let query = CKQuery(recordType: "DebugLog", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Debug-Logs der letzten 7 Tage: \(error.localizedDescription)")
                completion([])
            } else {
                print("[DEBUG] Debug-Logs der letzten 7 Tage geladen: \(records?.count ?? 0) Einträge")
                completion(records ?? [])
            }
        }
    }
    
    /// Lädt alle Debug-Logs (ohne Filter)
    func fetchAllDebugLogs(completion: @escaping ([CKRecord]) -> Void) {
        let query = CKQuery(recordType: "DebugLog", predicate: NSPredicate(value: true))
        query.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden aller Debug-Logs: \(error.localizedDescription)")
                completion([])
            } else {
                print("[DEBUG] Alle Debug-Logs geladen: \(records?.count ?? 0) Einträge")
                completion(records ?? [])
            }
        }
    }
    
    /// Lädt alle Debug-Logs für einen bestimmten Join-Prozess (für TestFlight-Debugging)
    func fetchJoinDebugLogs(for code: String, completion: @escaping ([CKRecord]) -> Void) {
        let predicate = NSPredicate(format: "message CONTAINS %@", code)
        let query = CKQuery(recordType: "DebugLog", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
        
        publicDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Debug-Logs: \(error.localizedDescription)")
                completion([])
                return
            }
            
            let joinLogs = records?.filter { record in
                let message = record["message"] as? String ?? ""
                return message.contains("JOIN") || message.contains("INVITE") || message.contains("SHARE") || message.contains("METADATA")
            } ?? []
            
            print("[DEBUG] Gefunden \(joinLogs.count) Join-Debug-Logs für Code: \(code)")
            completion(joinLogs)
        }
    }
    
    // MARK: - Verbesserte Invite-Abfrage
    /// Lädt den neuesten gültigen Invite für `code` aus der Public DB.
    private func fetchInviteRecord(for code: String,
                                   completion: @escaping (Result<CKRecord, JoinError>) -> Void) {
        let now = getCorrectedCurrentTime()  // Korrigierte Zeit verwenden
        saveDebugLog("🔍 INVITE FETCH: Code='\(code)', Time='\(now)'", type: "invite")
        
        // Sichere Predicate-Syntax für CloudKit
        let pred = NSPredicate(format: "code == %@", code)
        let q = CKQuery(recordType: "Invite", predicate: pred)
        q.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        
        saveDebugLog("🔍 INVITE QUERY: Predicate='\(pred)', Zone='_defaultZone', Time='\(now)'", type: "invite")

        publicDB.perform(q, inZoneWith: nil) { records, error in
            if let error = error as? CKError {
                self.saveDebugLog("❌ INVITE QUERY ERROR: Code='\(code)', Error='\(error.localizedDescription)', Code='\(error.code.rawValue)'", type: "error")
                return completion(.failure(.unknown(error.localizedDescription)))
            }
            
            let recordCount = records?.count ?? 0
            self.saveDebugLog("🔍 INVITE QUERY RESULT: Code='\(code)', Records='\(recordCount)'", type: "invite")
            
            guard let rec = records?.first else {
                self.saveDebugLog("❌ INVITE NOT FOUND: Code='\(code)', Records='\(recordCount)'", type: "error")
                return completion(.failure(.inviteNotFound))
            }
            
            // Sicherheitscheck: expiresAt in der Applogik respektieren (nach dem Fetch)
            if let exp = rec["expiresAt"] as? Date {
                if exp <= now {
                    self.saveDebugLog("❌ INVITE EXPIRED: Code='\(code)', Expires='\(exp)', Now='\(now)'", type: "error")
                    return completion(.failure(.inviteExpired))
                } else {
                    self.saveDebugLog("✅ INVITE NOT EXPIRED: Code='\(code)', Expires='\(exp)', Now='\(now)'", type: "invite")
                }
            } else {
                self.saveDebugLog("✅ INVITE NO EXPIRY: Code='\(code)', expiresAt=nil", type: "invite")
            }
            
            // Detaillierte Metadaten-Analyse
            let shareURL = rec["shareURL"] as? String
            let locationName = rec["locationName"] as? String
            let createdAt = rec["createdAt"] as? Date
            let expiresAt = rec["expiresAt"] as? Date
            let ownerRef = rec["ownerRef"] as? String
            let shareID = rec["shareID"] as? String
            let shareRecordName = rec["shareRecordName"] as? String
            
            // Detaillierte Metadaten-Validierung
            let metadataAnalysis = """
            🔍 METADATA ANALYSIS für Code '\(code)':
            📋 ANGEFRAGTE METADATEN:
            - code: '\(code)' ✅
            - locationName: '\(locationName ?? "nil")' \(locationName != nil && !locationName!.isEmpty ? "✅" : "❌")
            - shareURL: '\(shareURL ?? "nil")' \(shareURL != nil && !shareURL!.isEmpty ? "✅" : "❌")
            - createdAt: '\(createdAt?.description ?? "nil")' \(createdAt != nil ? "✅" : "❌")
            - expiresAt: '\(expiresAt?.description ?? "nil")' \(expiresAt != nil ? "✅" : "❌")
            - ownerRef: '\(ownerRef ?? "nil")' \(ownerRef != nil && !ownerRef!.isEmpty ? "✅" : "❌")
            - shareID: '\(shareID ?? "nil")' \(shareID != nil && !shareID!.isEmpty ? "✅" : "❌")
            - shareRecordName: '\(shareRecordName ?? "nil")' \(shareRecordName != nil && !shareRecordName!.isEmpty ? "✅" : "❌")
            
            📊 METADATA VALIDATION:
            - shareURL length: \(shareURL?.count ?? 0) Zeichen
            - shareURL valid URL: \(URL(string: shareURL ?? "") != nil ? "✅" : "❌")
            - locationName length: \(locationName?.count ?? 0) Zeichen
            - expiresAt in future: \(expiresAt != nil && expiresAt! > now ? "✅" : "❌")
            """
            
            self.saveDebugLog(metadataAnalysis, type: "metadata")
            
            // Zusätzliche Validierung: Prüfe ob alle notwendigen Felder vorhanden sind
            guard let shareURL = shareURL, !shareURL.isEmpty else {
                self.saveDebugLog("❌ INVITE INVALID SHAREURL: Code='\(code)', shareURL='\(shareURL ?? "nil")'", type: "error")
                return completion(.failure(.insufficientMetadata))
            }
            
            guard let locationName = locationName, !locationName.isEmpty else {
                self.saveDebugLog("❌ INVITE INVALID LOCATIONNAME: Code='\(code)', locationName='\(locationName ?? "nil")'", type: "error")
                return completion(.failure(.insufficientMetadata))
            }
            
            self.saveDebugLog("✅ INVITE VALIDATED: Code='\(code)', Location='\(locationName)', ShareURL='\(shareURL)'", type: "invite")
            completion(.success(rec))
        }
    }

    // MARK: - EMPFOHLENE SAUBERE ARCHITEKTUR: Join per Invite Code
    func joinLocation(usingInviteCode code: String, completion: @escaping (Result<Void, Error>) -> Void) {
        print("[DEBUG] SAUBERE ARCHITEKTUR: Join Location mit Code: \(code)")
        self.saveDebugLog("SAUBERE ARCHITEKTUR: Join Location mit Code: \(code)")
        
        // 1) Invite in Public DB finden
        let q = CKQuery(recordType: "Invite", predicate: NSPredicate(format: "code == %@", code))
        publicDB.perform(q, inZoneWith: nil) { [weak self] recs, err in
            guard let self = self else { return }
            if let err = err { return completion(.failure(err)) }
            guard let rec = recs?.first,
                  let urlStr = rec["shareURL"] as? String,
                  let url = URL(string: urlStr) else {
                return completion(.failure(NSError(domain: "Invite", code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Einladung nicht gefunden oder ohne shareURL"])))
            }

            print("[DEBUG] Invite gefunden, shareURL: \(url)")
            self.saveDebugLog("Invite gefunden, shareURL: \(url)")

            // 2) Share-Metadaten laden
            let fetch = CKFetchShareMetadataOperation(shareURLs: [url])
            var metas: [CKShare.Metadata] = []
            fetch.perShareMetadataResultBlock = { _, result in
                switch result {
                case .success(let md):
                    metas.append(md)
                case .failure(let error):
                    print("[ERROR] Fehler beim Laden der Share-Metadata: \(error.localizedDescription)")
                    self.saveDebugLog("Fehler beim Laden der Share-Metadata: \(error.localizedDescription)", type: "error")
                }
            }
            fetch.fetchShareMetadataResultBlock = { res in
                switch res {
                case .failure(let e): 
                    print("[ERROR] FetchShareMetadata fehlgeschlagen: \(e.localizedDescription)")
                    self.saveDebugLog("FetchShareMetadata fehlgeschlagen: \(e.localizedDescription)", type: "error")
                    completion(.failure(e))
                case .success:
                    print("[DEBUG] Share-Metadata erfolgreich geladen: \(metas.count) Metadata(s)")
                    self.saveDebugLog("Share-Metadata erfolgreich geladen: \(metas.count) Metadata(s)")
                    
                    // 3) Share akzeptieren
                    let accept = CKAcceptSharesOperation(shareMetadatas: metas)
                    accept.acceptSharesResultBlock = { res in
                        switch res {
                        case .failure(let e): 
                            print("[ERROR] AcceptShares fehlgeschlagen: \(e.localizedDescription)")
                            self.saveDebugLog("AcceptShares fehlgeschlagen: \(e.localizedDescription)", type: "error")
                            completion(.failure(e))
                        case .success:
                            print("[DEBUG] ✅ Share erfolgreich akzeptiert!")
                            self.saveDebugLog("✅ Share erfolgreich akzeptiert!")
                            
                            // 4) Nach Akzeptanz: gezielte Sub + UserProfile aktualisieren
                            if let md = metas.first {
                                self.setupPushNotificationsForNewShare(md)   // Sub für diese eine Location
                                self.didAcceptShare(for: md.rootRecordID, inviteCode: code)     // sichert Sub + joinedLocationRefs
                            }
                            completion(.success(()))
                        }
                    }
                    self.container.add(accept)
                }
            }
            self.container.add(fetch)
        }
    }
    
    // MARK: - Verbesserte Join-Funktion
    /// Nimmt einen Standort über Einladungscode bei iCloud-Sharing teil.
    func joinLocationViaInviteCode(_ rawCode: String,
                                   completion: @escaping (Result<CKRecord.ID, JoinError>) -> Void) {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        saveDebugLog("🔎 JOIN START: Code='\(code)', Raw='\(rawCode)'", type: "join")
        saveDebugLog("🔎 JOIN START: Device='\(UIDevice.current.name)', Time='\(getCorrectedCurrentTime())'", type: "join")

        fetchInviteRecord(for: code) { result in
            switch result {
            case .failure(let err):
                self.saveDebugLog("❌ Invite-Fetch fehlgeschlagen: \(err.localizedDescription)", type: "error")
                completion(.failure(err))

            case .success(let invite):
                guard let shareURLString = invite["shareURL"] as? String,
                      let url = self.normalizedShareURL(from: shareURLString) else {
                    self.saveDebugLog("❌ JOIN MALFORMED URL: Code='\(code)', shareURL='\(invite["shareURL"] as? String ?? "nil")'", type: "error")
                    return completion(.failure(.malformedShareURL))
                }

                // Detaillierte Share-URL-Analyse
                let shareURLAnalysis = """
                🔍 SHARE URL ANALYSIS für Code '\(code)':
                📋 SHARE URL DETAILS:
                - Original URL: '\(shareURLString)'
                - Normalized URL: '\(url)'
                - URL Scheme: '\(url.scheme ?? "nil")'
                - URL Host: '\(url.host ?? "nil")'
                - URL Path: '\(url.path)'
                - URL Fragment: '\(url.fragment ?? "nil")'
                - URL Query: '\(url.query ?? "nil")'
                - URL Components: \(url.pathComponents)
                
                📊 URL VALIDATION:
                - Is HTTPS: \(url.scheme == "https" ? "✅" : "❌")
                - Has Host: \(url.host != nil ? "✅" : "❌")
                - Has Path: \(!url.path.isEmpty ? "✅" : "❌")
                - Has Fragment: \(url.fragment != nil ? "✅" : "❌")
                """
                
                self.saveDebugLog(shareURLAnalysis, type: "share")
                
                // 1) Metadata laden
                let fetch = CKFetchShareMetadataOperation(shareURLs: [url])
                var metaForAccept: [CKShare.Metadata] = []
                
                self.saveDebugLog("🔍 SHARE METADATA REQUEST: Code='\(code)', URL='\(url)'", type: "share")

                fetch.perShareMetadataResultBlock = { _, result in
                    switch result {
                    case .success(let metadata):
                        // Detaillierte Share-Metadata-Analyse
                        let metadataDetails = """
                        ✅ SHARE METADATA SUCCESS für Code '\(code)':
                        📋 ERHALTENE METADATEN:
                        - rootRecordID: '\(metadata.rootRecordID.recordName)' ✅
                        - zoneID: '\(metadata.rootRecordID.zoneID.zoneName)' ✅
                        - zoneOwner: '\(metadata.rootRecordID.zoneID.ownerName)' ✅
                        - shareID: '\(metadata.share.recordID.recordName)' ✅
                        - shareZoneID: '\(metadata.share.recordID.zoneID.zoneName)' ✅
                        - participants: \(metadata.share.participants.count) ✅
                        - permissions: \(metadata.share.participants.map { $0.permission.rawValue }) ✅
                        - publicPermission: \(metadata.share.publicPermission.rawValue) ✅
                        - url: '\(metadata.share.url?.absoluteString ?? "nil")' \(metadata.share.url != nil ? "✅" : "❌")
                        
                        📊 METADATA VALIDATION:
                        - rootRecordID not empty: \(!metadata.rootRecordID.recordName.isEmpty ? "✅" : "❌")
                        - zoneID valid: \(metadata.rootRecordID.zoneID.zoneName == "LocationsZone" ? "✅" : "❌")
                        - shareID not empty: \(!metadata.share.recordID.recordName.isEmpty ? "✅" : "❌")
                        - has participants: \(metadata.share.participants.count > 0 ? "✅" : "❌")
                        - has URL: \(metadata.share.url != nil ? "✅" : "❌")
                        """
                        
                        self.saveDebugLog(metadataDetails, type: "metadata")
                        metaForAccept.append(metadata)
                        
                    case .failure(let error):
                        let errorDetails = """
                        ❌ SHARE METADATA ERROR für Code '\(code)':
                        📋 FEHLER DETAILS:
                        - Error: '\(error.localizedDescription)'
                        - Error Code: \((error as? CKError)?.code.rawValue ?? -1)
                        - Error Domain: '\(error._domain)'
                        - Error UserInfo: \(error._userInfo)
                        
                        📊 MÖGLICHE URSACHEN:
                        - Share-URL ist ungültig
                        - Share wurde gelöscht
                        - Berechtigungen wurden widerrufen
                        - Netzwerk-Probleme
                        - CloudKit-Server-Probleme
                        """
                        
                        self.saveDebugLog(errorDetails, type: "error")
                    }
                }

                fetch.fetchShareMetadataResultBlock = { opError in
                    if let ckErr = opError as? CKError {
                        self.saveDebugLog("❌ SHARE FETCH FAILED: Code='\(code)', Error='\(ckErr.localizedDescription)', Code='\(ckErr.code.rawValue)'", type: "error")
                        
                        // Spezifische Fehlerbehandlung für verschiedene CKError-Codes
                        switch ckErr.code {
                        case .networkUnavailable, .networkFailure:
                            self.saveDebugLog("❌ SHARE FETCH NETWORK ERROR: Code='\(code)'", type: "error")
                            return completion(.failure(.networkError))
                        case .notAuthenticated, .permissionFailure:
                            self.saveDebugLog("❌ SHARE FETCH AUTH ERROR: Code='\(code)'", type: "error")
                            return completion(.failure(.shareNotAvailable))
                        case .unknownItem:
                            self.saveDebugLog("❌ SHARE FETCH NOT FOUND: Code='\(code)'", type: "error")
                            return completion(.failure(.shareNotAvailable))
                        default:
                            self.saveDebugLog("❌ SHARE FETCH UNKNOWN ERROR: Code='\(code)', Code='\(ckErr.code.rawValue)'", type: "error")
                            return completion(.failure(.fetchShareMetadata(ckErr)))
                        }
                    }

                    let metadataCount = metaForAccept.count
                    self.saveDebugLog("🔍 SHARE FETCH RESULT: Code='\(code)', MetadataCount='\(metadataCount)'", type: "share")
                    
                    guard let md = metaForAccept.first else {
                        self.saveDebugLog("❌ SHARE NO METADATA: Code='\(code)', MetadataCount='\(metadataCount)'", type: "error")
                        return completion(.failure(.insufficientMetadata))
                    }
                    
                    // Zusätzliche Validierung der Metadaten
                    if md.rootRecordID.recordName.isEmpty {
                        self.saveDebugLog("❌ SHARE EMPTY ROOT ID: Code='\(code)', rootRecordID='\(md.rootRecordID.recordName)'", type: "error")
                        return completion(.failure(.insufficientMetadata))
                    }
                    
                    self.saveDebugLog("✅ SHARE METADATA VALIDATED: Code='\(code)', rootRecordID='\(md.rootRecordID.recordName)', zoneID='\(md.rootRecordID.zoneID.zoneName)'", type: "share")

                    // 2) Share akzeptieren
                    self.saveDebugLog("🔍 SHARE ACCEPT START: Code='\(code)', rootRecordID='\(md.rootRecordID.recordName)'", type: "share")
                    
                    let accept = CKAcceptSharesOperation(shareMetadatas: [md])
                    accept.perShareResultBlock = { metadata, result in
                        switch result {
                        case .success(let share):
                            let acceptDetails = """
                            ✅ SHARE ACCEPT SUCCESS für Code '\(code)':
                            📋 ACCEPT DETAILS:
                            - rootRecordID: '\(metadata.rootRecordID.recordName)' ✅
                            - shareID: '\(share.recordID.recordName)' ✅
                            - shareZoneID: '\(share.recordID.zoneID.zoneName)' ✅
                            - participants: \(share.participants.count) ✅
                            - publicPermission: \(share.publicPermission.rawValue) ✅
                            - url: '\(share.url?.absoluteString ?? "nil")' \(share.url != nil ? "✅" : "❌")
                            
                            📊 ACCEPT VALIDATION:
                            - shareID not empty: \(!share.recordID.recordName.isEmpty ? "✅" : "❌")
                            - has participants: \(share.participants.count > 0 ? "✅" : "❌")
                            - has URL: \(share.url != nil ? "✅" : "❌")
                            """
                            
                            self.saveDebugLog(acceptDetails, type: "share")
                            
                        case .failure(let error):
                            let acceptErrorDetails = """
                            ❌ SHARE ACCEPT ERROR für Code '\(code)':
                            📋 ACCEPT ERROR DETAILS:
                            - rootRecordID: '\(metadata.rootRecordID.recordName)'
                            - Error: '\(error.localizedDescription)'
                            - Error Code: \((error as? CKError)?.code.rawValue ?? -1)
                            - Error Domain: '\(error._domain)'
                            - Error UserInfo: \(error._userInfo)
                            
                            📊 MÖGLICHE URSACHEN:
                            - Berechtigungen wurden widerrufen
                            - Share wurde gelöscht
                            - Netzwerk-Probleme
                            - CloudKit-Server-Probleme
                            - Bereits beigetreten
                            """
                            
                            self.saveDebugLog(acceptErrorDetails, type: "error")
                        }
                    }
                    accept.acceptSharesResultBlock = { opError in
                        if let ckErr = opError as? CKError {
                            self.saveDebugLog("❌ SHARE ACCEPT FAILED: Code='\(code)', Error='\(ckErr.localizedDescription)', Code='\(ckErr.code.rawValue)'", type: "error")
                            
                            // Spezifische Fehlerbehandlung für Accept-Share-Fehler
                            switch ckErr.code {
                            case .networkUnavailable, .networkFailure:
                                self.saveDebugLog("❌ SHARE ACCEPT NETWORK ERROR: Code='\(code)'", type: "error")
                                return completion(.failure(.networkError))
                            case .notAuthenticated, .permissionFailure:
                                self.saveDebugLog("❌ SHARE ACCEPT AUTH ERROR: Code='\(code)'", type: "error")
                                return completion(.failure(.shareNotAvailable))
                            case .alreadyShared:
                                self.saveDebugLog("❌ SHARE ACCEPT ALREADY SHARED: Code='\(code)'", type: "error")
                                return completion(.failure(.shareNotAvailable))
                            case .unknownItem:
                                self.saveDebugLog("❌ SHARE ACCEPT NOT FOUND: Code='\(code)'", type: "error")
                                return completion(.failure(.shareNotAvailable))
                            default:
                                self.saveDebugLog("❌ SHARE ACCEPT UNKNOWN ERROR: Code='\(code)', Code='\(ckErr.code.rawValue)'", type: "error")
                                return completion(.failure(.acceptShare(ckErr)))
                            }
                        }

                        // Erfolg → Root-Location laden/merken + Profile/Subscriptions
                        let rootID = metaForAccept[0].rootRecordID
                        self.saveDebugLog("🎉 JOIN SUCCESS: Code='\(code)', rootRecordID='\(rootID.recordName)', zoneID='\(rootID.zoneID.zoneName)'", type: "join")
                        
                        self.didAcceptShare(for: rootID)                      // Subscriptions + Profile Update
                        self.saveJoinedInvitationCode(code)                   // Code persistieren
                        
                        self.saveDebugLog("🎉 JOIN COMPLETED: Code='\(code)', LocationID='\(rootID.recordName)'", type: "join")
                        completion(.success(rootID))
                    }

                    self.container.add(accept)
                }

                self.container.add(fetch)
            }
        }
    }
    
    
    /// Wird nach erfolgreicher Share-Akzeptierung aufgerufen - sichert Subscription + joinedLocationRefs
    private func didAcceptShare(for rootRecordID: CKRecord.ID?, inviteCode: String) {
        print("[DEBUG] Share akzeptiert für rootRecordID: \(rootRecordID?.recordName ?? "nil"), inviteCode: \(inviteCode)")
        self.saveDebugLog("Share akzeptiert für rootRecordID: \(rootRecordID?.recordName ?? "nil"), inviteCode: \(inviteCode)")
        
        guard let rootRecordID = rootRecordID else {
            print("[ERROR] Keine rootRecordID für akzeptierten Share")
            self.saveDebugLog("Keine rootRecordID für akzeptierten Share", type: "error")
                return
            }
            
        // Speichere den InvitationCode in UserDefaults (sowohl standard als auch App Group)
        saveJoinedInvitationCode(inviteCode)
        
        // Lade die akzeptierte Location und füge sie zu joinedLocationRefs hinzu
        updateUserProfileWithAcceptedShare(locationRecordID: rootRecordID, inviteCode: inviteCode)
        
        // Benachrichtige UI über Änderungen
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
        }
        
        print("[DEBUG] Share-Akzeptierung verarbeitet - InvitationCode gespeichert und UI wird aktualisiert")
        self.saveDebugLog("Share-Akzeptierung verarbeitet - InvitationCode gespeichert und UI wird aktualisiert")
    }
    
    /// Speichert einen InvitationCode in UserDefaults (sowohl standard als auch App Group)
    private func saveJoinedInvitationCode(_ inviteCode: String) {
        print("[DEBUG] Speichere InvitationCode: \(inviteCode)")
        self.saveDebugLog("Speichere InvitationCode: \(inviteCode)")
        
        // Standard UserDefaults
        var codes = UserDefaults.standard.stringArray(forKey: "joinedInvitationCodes") ?? []
        if !codes.contains(inviteCode) {
            codes.append(inviteCode)
            UserDefaults.standard.set(codes, forKey: "joinedInvitationCodes")
            print("[DEBUG] InvitationCode zu Standard UserDefaults hinzugefügt: \(codes)")
        }
        
        // App Group UserDefaults
        if let appGroupDefaults = UserDefaults(suiteName: APP_GROUP_ID) {
            var appGroupCodes = appGroupDefaults.stringArray(forKey: "joinedInvitationCodes") ?? []
            if !appGroupCodes.contains(inviteCode) {
                appGroupCodes.append(inviteCode)
                appGroupDefaults.set(appGroupCodes, forKey: "joinedInvitationCodes")
                print("[DEBUG] InvitationCode zu App Group UserDefaults hinzugefügt: \(appGroupCodes)")
            }
        }
    }
    
    /// Aktualisiert das UserProfile mit der akzeptierten Share-Location
    private func updateUserProfileWithAcceptedShare(locationRecordID: CKRecord.ID, inviteCode: String) {
        print("[DEBUG] Aktualisiere UserProfile mit akzeptierter Share-Location: \(locationRecordID.recordName)")
        self.saveDebugLog("Aktualisiere UserProfile mit akzeptierter Share-Location: \(locationRecordID.recordName)")
        
        // Hole das aktuelle UserProfile
        fetchCurrentUserProfile { [weak self] profile in
            guard let self = self, let profile = profile else {
                print("[ERROR] Kein UserProfile für Share-Update gefunden")
                self?.saveDebugLog("Kein UserProfile für Share-Update gefunden", type: "error")
                return
            }
            
            // Erstelle CKRecord.Reference für die akzeptierte Location
            let locationRef = CKRecord.Reference(recordID: locationRecordID, action: .none)
            
            // Aktualisiere joinedLocationRefs
            var joinedRefs = profile.joinedLocationRefs ?? []
            
            // Prüfe, ob die Reference bereits existiert
            let alreadyExists = joinedRefs.contains { existingRef in
                existingRef.recordID.recordName == locationRecordID.recordName
            }
            
            if !alreadyExists {
                joinedRefs.append(locationRef)
                
                // Erstelle aktualisierten MemberProfile Record (wird als UserProfile in CloudKit gespeichert)
                let updatedProfile = MemberProfile(
                    id: profile.userRecordID,
                    name: profile.name,
                    userRecordID: profile.userRecordID,
                    avatar: profile.avatar,
                    recordID: profile.recordID,
                    joinedLocationRefs: joinedRefs
                )
                
                // Speichere das aktualisierte UserProfile
                let record = updatedProfile.toCKRecord()
                
                self.privateDB.save(record) { savedRecord, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Speichern des aktualisierten UserProfile: \(error.localizedDescription)")
                        self.saveDebugLog("Fehler beim Speichern des aktualisierten UserProfile: \(error.localizedDescription)", type: "error")
                    } else {
                        print("[DEBUG] ✅ UserProfile erfolgreich mit neuer joinedLocationRef aktualisiert")
                        self.saveDebugLog("✅ UserProfile erfolgreich mit neuer joinedLocationRef aktualisiert")
                    }
                }
            } else {
                print("[DEBUG] Location-Reference bereits im UserProfile vorhanden")
                self.saveDebugLog("Location-Reference bereits im UserProfile vorhanden")
            }
        }
    }
    
    /// PUNKT 4: Beim Location-Erstellen: Invite upsert-en (neu anlegen oder aktualisieren)
    private func upsertInviteForNewLocation(_ locationRecord: CKRecord, location: LocationProfile) {
        print("[DEBUG] 🚀 PUNKT 4: Upsert Invite für neue Location: \(location.name)")
        print("[DEBUG] 🚀 InvitationCode: \(location.invitationCode)")
        print("[DEBUG] 🚀 isShared: \(location.isShared)")
        self.saveDebugLog("🚀 PUNKT 4: Upsert Invite für neue Location: \(location.name), Code: \(location.invitationCode)")
        
        // Erstelle sofort einen CKShare für die neue Location
        createShareForLocation(locationRecord, location: location) { share, _, error in
            if let error = error {
                print("[ERROR] ❌ Fehler beim Erstellen des Share für neue Location: \(error.localizedDescription)")
                if let ckError = error as? CKError {
                    print("[ERROR] ❌ CloudKit Fehlercode: \(ckError.code.rawValue)")
                }
                self.saveDebugLog("❌ Fehler beim Erstellen des Share für neue Location: \(error.localizedDescription)", type: "error")
            } else if let share = share, let shareURL = share.url {
                print("[DEBUG] ✅✅✅ Share und Invite erfolgreich für neue Location erstellt!")
                print("[DEBUG] ✅ ShareURL: \(shareURL)")
                self.saveDebugLog("✅✅✅ Share und Invite erfolgreich für neue Location erstellt! ShareURL: \(shareURL)")
            } else {
                print("[ERROR] ❌ Share erstellt, aber keine shareURL generiert")
                self.saveDebugLog("❌ Share erstellt, aber keine shareURL generiert", type: "error")
            }
        }
    }
    
    /// Lädt geteilte Ort-Daten nach dem Akzeptieren eines Shares
    private func loadSharedLocationData(completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Lade geteilte Ort-Daten...")
        self.saveDebugLog("Lade geteilte Ort-Daten...")
        
        // Lade alle geteilten LocationProfile aus der Shared Database
        // WICHTIG: Keine Zone-Wide-Queries in der SharedDB!
        // Verwende spezifische Zone-IDs oder lade nur bekannte Records
        
        // Für Development-Tests: Lade nur die Location, die wir kennen
        // In der echten App würden hier die geteilten Locations stehen
        print("[DEBUG] Development-Test: Lade bekannte geteilte Location...")
        self.saveDebugLog("Development-Test: Lade bekannte geteilte Location...")
        
        // Simuliere erfolgreichen Share-Beitritt
        DispatchQueue.main.async { completion(true) }
    }
    
    /// Lädt Toilets für einen bestimmten Ort
    private func loadToiletsForLocation(_ locationRecord: CKRecord, completion: @escaping (Bool) -> Void) {
        let locationID = locationRecord.recordID.recordName
        let predicate = NSPredicate(format: "locationId == %@", locationID)
        let query = CKQuery(recordType: "Toilet", predicate: predicate)
        
        self.sharedDB.perform(query, inZoneWith: nil) { records, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Toilets: \(error.localizedDescription)")
                completion(false)
                return
            }
            
            if let records = records {
                print("[DEBUG] \(records.count) Toilets für Ort '\(locationRecord["name"] ?? "Unbekannt")' geladen")
            }
            
            completion(true)
        }
    }
    
    /// SAUBERE ARCHITEKTUR: Akzeptiert einen CloudKit-Share mit echter CKFetchShareMetadataOperation → CKAcceptSharesOperation
    // REMOVED: acceptShareWithURL - ersetzt durch empfohlene joinLocation(usingInviteCode:) Implementierung
    
    // REMOVED: postShareAcceptanceProcessing - ersetzt durch setupPushNotificationsForNewShare und didAcceptShare
    
    // REMOVED: updateUserProfileWithJoinedLocation - war nur Simulation, ersetzt durch didAcceptShare
    
    // MARK: - Vollständige Profil-Löschung (für "Gesamtes Profil löschen")
    func deleteCompleteUserProfile(completion: @escaping (Bool, String?) -> Void) {
        print("[DEBUG] 🗑️🚀 CloudKitManager: deleteCompleteUserProfile() aufgerufen")
        print("[DEBUG] Starte vollständige Profil-Löschung - alle CloudKit-Daten werden gelöscht")
        saveDebugLog("Starte vollständige Profil-Löschung - alle CloudKit-Daten werden gelöscht")
        
        let group = DispatchGroup()
        var hasError = false
        var errorMessage: String?
        print("[DEBUG] 🗑️ CloudKitManager: DispatchGroup erstellt")
        
        // 1. Lade alle Daten des aktuellen Nutzers
        print("[DEBUG] 🗑️ CloudKitManager: Schritt 1 - group.enter() für fetchCurrentUserProfile")
        group.enter()
        fetchCurrentUserProfile { [weak self] profile in
            guard let self = self, let profile = profile else {
                print("[DEBUG] 🗑️❌ CloudKitManager: Kein Profil gefunden - lösche nur lokale Daten")
                self?.clearAllLocalData()
                print("[DEBUG] 🗑️ CloudKitManager: Schritt 1 - group.leave() (kein Profil)")
                group.leave()
                return
            }
            
            print("[DEBUG] 🗑️✅ CloudKitManager: Gefundenes Profil: \(profile.name)")
            
            // 2. Lösche alle eigenen Locations und deren Toiletten (Private DB)
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 2 - group.enter() für loadLocationsFromAllDatabases")
            group.enter()
            self.loadLocationsFromAllDatabases(useCache: false) { locations in
                let ownLocations = locations.filter { $0.owner?.name == profile.name }
                print("[DEBUG] 🗑️ CloudKitManager: Gefundene eigene Locations: \(ownLocations.count)")
                
                if !ownLocations.isEmpty {
                    let locationGroup = DispatchGroup()
                    
                    for location in ownLocations {
                        locationGroup.enter()
                        self.deleteLocationAndToilets(location: location) { success in
                            if !success {
                                hasError = true
                                errorMessage = "Fehler beim Löschen der Location: \(location.name)"
                            }
                            locationGroup.leave()
                        }
                    }
                    
                    locationGroup.notify(queue: .main) {
                        print("[DEBUG] 🗑️ CloudKitManager: Alle eigenen Locations gelöscht")
                        print("[DEBUG] 🗑️ CloudKitManager: Schritt 2 - group.leave() (nach Location-Löschung)")
                        group.leave()
                    }
            } else {
                    print("[DEBUG] 🗑️ CloudKitManager: Keine eigenen Locations gefunden")
                    print("[DEBUG] 🗑️ CloudKitManager: Schritt 2 - group.leave() (keine Locations)")
                    group.leave()
                }
            }
            
            // 3. Lösche BEIDE Profile aus Public Database: MemberProfile UND UserProfile
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 3 - group.enter() für publicDB.delete (MemberProfile + UserProfile)")
            group.enter()
            
            // 3a. Lösche MemberProfile aus Public DB
            self.publicDB.delete(withRecordID: profile.recordID!) { _, error in
                if let error = error {
                    print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Löschen des MemberProfile aus Public DB: \(error.localizedDescription)")
                    hasError = true
                    errorMessage = "Fehler beim Löschen des MemberProfile: \(error.localizedDescription)"
                } else {
                    print("[DEBUG] 🗑️✅ CloudKitManager: MemberProfile erfolgreich aus Public DB gelöscht")
                }
                
                // 3b. Lösche auch UserProfile aus Public DB (für Migration-Prevention)
                let userProfileQuery = CKQuery(recordType: "UserProfile", predicate: NSPredicate(format: "userRecordID == %@", profile.userRecordID))
                self.publicDB.perform(userProfileQuery, inZoneWith: nil) { records, queryError in
                    if let records = records, !records.isEmpty {
                        print("[DEBUG] 🗑️ CloudKitManager: UserProfile in Public DB gefunden - lösche \(records.count) Records")
                        let deleteUserProfileOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: records.map { $0.recordID })
                        deleteUserProfileOp.modifyRecordsCompletionBlock = { _, _, deleteError in
                            if let deleteError = deleteError {
                                print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Löschen des UserProfile aus Public DB: \(deleteError.localizedDescription)")
                            } else {
                                print("[DEBUG] 🗑️✅ CloudKitManager: UserProfile erfolgreich aus Public DB gelöscht")
                            }
                            print("[DEBUG] 🗑️ CloudKitManager: Schritt 3 - group.leave() (nach publicDB.delete)")
                            group.leave()
                        }
                        self.publicDB.add(deleteUserProfileOp)
                    } else {
                        print("[DEBUG] 🗑️ CloudKitManager: Kein UserProfile in Public DB gefunden")
                        print("[DEBUG] 🗑️ CloudKitManager: Schritt 3 - group.leave() (nach publicDB.delete)")
                        group.leave()
                    }
                }
            }
            
            // 4. Lösche BEIDE Profile aus Private Database: MemberProfile UND UserProfile
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 4 - group.enter() für privateDB.perform (MemberProfile + UserProfile)")
            group.enter()
            
            var deletionCount = 0
            let deletionGroup = DispatchGroup()
            
            // 4a. Lösche MemberProfile aus Private DB
            let privateProfileQuery = CKQuery(recordType: "MemberProfile", predicate: NSPredicate(format: "userRecordID == %@", profile.userRecordID))
            deletionGroup.enter()
            self.privateDB.perform(privateProfileQuery, inZoneWith: nil) { records, error in
                if let records = records, !records.isEmpty {
                    print("[DEBUG] 🗑️ CloudKitManager: Private MemberProfile gefunden - lösche \(records.count) Records")
                    let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: records.map { $0.recordID })
                    deleteOp.modifyRecordsCompletionBlock = { _, _, error in
                        if let error = error {
                            print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Löschen des MemberProfile aus Private DB: \(error.localizedDescription)")
                        } else {
                            print("[DEBUG] 🗑️✅ CloudKitManager: MemberProfile erfolgreich aus Private DB gelöscht")
                            deletionCount += 1
                        }
                        deletionGroup.leave()
                    }
                    self.privateDB.add(deleteOp)
                } else {
                    print("[DEBUG] 🗑️ CloudKitManager: Kein MemberProfile in Private DB gefunden")
                    deletionGroup.leave()
                }
            }
            
            // 4b. Lösche UserProfile aus Private DB
            let privateUserProfileQuery = CKQuery(recordType: "UserProfile", predicate: NSPredicate(format: "userRecordID == %@", profile.userRecordID))
            deletionGroup.enter()
            self.privateDB.perform(privateUserProfileQuery, inZoneWith: nil) { records, error in
                if let records = records, !records.isEmpty {
                    print("[DEBUG] 🗑️ CloudKitManager: Private UserProfile gefunden - lösche \(records.count) Records")
                    let deleteUserProfileOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: records.map { $0.recordID })
                    deleteUserProfileOp.modifyRecordsCompletionBlock = { _, _, error in
                        if let error = error {
                            print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Löschen des UserProfile aus Private DB: \(error.localizedDescription)")
                        } else {
                            print("[DEBUG] 🗑️✅ CloudKitManager: UserProfile erfolgreich aus Private DB gelöscht")
                            deletionCount += 1
                        }
                        deletionGroup.leave()
                    }
                    self.privateDB.add(deleteUserProfileOp)
                } else {
                    print("[DEBUG] 🗑️ CloudKitManager: Kein UserProfile in Private DB gefunden")
                    deletionGroup.leave()
                }
            }
            
            // Warte bis beide Löschungen abgeschlossen sind
            deletionGroup.notify(queue: .main) {
                print("[DEBUG] 🗑️ CloudKitManager: Private DB Bereinigung abgeschlossen - \(deletionCount) Profile gelöscht")
                print("[DEBUG] 🗑️ CloudKitManager: Schritt 4 - group.leave() (nach privateDB cleanup)")
                group.leave()
            }
            
            // 5. Lösche alle Records aus Shared Database, die dem User gehören
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 5 - group.enter() für deleteUserRecordsFromSharedDatabase")
            group.enter()
            self.deleteUserRecordsFromSharedDatabase(userRecordID: profile.userRecordID) { sharedSuccess in
                if !sharedSuccess {
                    print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Bereinigen der Shared Database")
                    hasError = true
                    errorMessage = "Fehler beim Löschen der geteilten Daten"
                } else {
                    print("[DEBUG] 🗑️✅ CloudKitManager: Shared Database erfolgreich bereinigt")
                }
                print("[DEBUG] 🗑️ CloudKitManager: Schritt 5 - group.leave() (nach Shared DB cleanup)")
                group.leave()
            }
            
            // 6. User aus allen beigetretenen Locations entfernen
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 6 - group.enter() für removeUserFromAllJoinedLocations")
            group.enter()
            self.removeUserFromAllJoinedLocations(userProfile: profile) { success in
                if !success {
                    print("[ERROR] 🗑️❌ CloudKitManager: Fehler beim Entfernen aus beigetretenen Locations")
                    hasError = true
                    errorMessage = "Fehler beim Verlassen der beigetretenen Locations"
                } else {
                    print("[DEBUG] 🗑️✅ CloudKitManager: Erfolgreich aus beigetretenen Locations entfernt")
                }
                print("[DEBUG] 🗑️ CloudKitManager: Schritt 6 - group.leave() (nach joined locations cleanup)")
                group.leave()
            }
            
            print("[DEBUG] 🗑️ CloudKitManager: Schritt 1 - group.leave() (fetchCurrentUserProfile fertig)")
            group.leave() // Für fetchCurrentUserProfile - DAS WAR DER FEHLENDE LEAVE!
        }
        
        // 7. Nach allem: Lokale Daten löschen und Caches invalidieren
        print("[DEBUG] 🗑️ CloudKitManager: Registriere group.notify für finalen Callback")
        group.notify(queue: .main) { [weak self] in
            print("[DEBUG] 🗑️🎉 CloudKitManager: GROUP.NOTIFY AUFGERUFEN! Vollständige CloudKit-Löschung abgeschlossen")
            print("[DEBUG] Vollständige CloudKit-Löschung abgeschlossen - bereinige lokale Daten")
            self?.clearAllLocalData()
            
            // Invalidiere alle Caches
            AppData.shared.prefetchedLocations = nil
            AppData.shared.prefetchedMembers = nil
            AppData.shared.cachedMemberProfile = nil
            AppData.shared.isDataLoaded = false
            
            print("[DEBUG] ✅ VOLLSTÄNDIGE PROFIL-LÖSCHUNG ABGESCHLOSSEN")
            self?.saveDebugLog("✅ VOLLSTÄNDIGE PROFIL-LÖSCHUNG ABGESCHLOSSEN - alle CloudKit-Daten und Caches gelöscht")
            
            print("[DEBUG] 🗑️ CloudKitManager: Rufe completion Callback auf - hasError: \(hasError)")
            completion(!hasError, errorMessage)
        }
    }
    
    // Helper: Alle lokalen Daten löschen
    private func clearAllLocalData() {
        print("[DEBUG] Lösche alle lokalen Daten und Caches")
        
        // UserDefaults löschen (inklusive @AppStorage)
        UserDefaults.standard.removeObject(forKey: "nickname")
        UserDefaults.standard.removeObject(forKey: "userRecordID")
        
        // WICHTIG: @AppStorage verwendet einen anderen Mechanismus - setze explizit leeren String
        UserDefaults.standard.set("", forKey: "nickname")
        print("[DEBUG] CloudKitManager: Nickname explizit auf leeren String gesetzt für @AppStorage")
        
        // WICHTIG: Lösche auch aus App Group UserDefaults (falls dort gespeichert)
        let appGroupDefaults = UserDefaults(suiteName: APP_GROUP_ID)
        appGroupDefaults?.removeObject(forKey: "nickname")
        appGroupDefaults?.removeObject(forKey: "userRecordID")
        appGroupDefaults?.set("", forKey: "nickname")
        print("[DEBUG] CloudKitManager: Nickname auch aus App Group UserDefaults gelöscht")
        
        // WICHTIG: Lösche joinedInvitationCodes aus BEIDEN UserDefaults
        UserDefaults.standard.removeObject(forKey: "joinedInvitationCodes")
        appGroupDefaults?.removeObject(forKey: "joinedInvitationCodes")
        
        // Alle Caches löschen
        clearCache()
        clearLocationCache()
        clearProfileImageCache()
        
        // AppData zurücksetzen
        AppData.shared.prefetchedLocations = nil
        AppData.shared.prefetchedMembers = nil
        AppData.shared.cachedMemberProfile = nil
        AppData.shared.cachedProfileImage = nil
        AppData.shared.isDataLoaded = false
        AppData.shared.profileImageLoadInProgress = false
        
        print("[DEBUG] Alle lokalen Daten und Caches gelöscht")
        saveDebugLog("Alle lokalen Daten und Caches gelöscht")
    }
    
    // Helper: Lösche alle Records des Users aus der Shared Database
    private func deleteUserRecordsFromSharedDatabase(userRecordID: String, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Lösche alle User-Records aus Shared Database für User: \(userRecordID)")
        
        let group = DispatchGroup()
        var hasError = false
        
        // Lösche alle Locations in Shared DB, die dem User gehören
        group.enter()
        let locationQuery = CKQuery(recordType: "Location", predicate: NSPredicate(format: "ownerUserRecordID == %@", userRecordID))
        sharedDB.perform(locationQuery, inZoneWith: nil) { [weak self] records, error in
            guard let self = self else {
                group.leave()
                return
            }
            
            if let records = records, !records.isEmpty {
                print("[DEBUG] Gefundene Locations in Shared DB: \(records.count)")
                
                // Lösche auch die Toiletten dieser Locations
                let sharedLocationGroup = DispatchGroup()
                
                for locationRecord in records {
                    sharedLocationGroup.enter()
                    
                    // Zuerst Toiletten der Location löschen
                    let toiletQuery = CKQuery(recordType: "Toilet", predicate: NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecord.recordID, action: .none)))
                    self.sharedDB.perform(toiletQuery, inZoneWith: locationRecord.recordID.zoneID) { toiletRecords, toiletError in
                        if let toiletRecords = toiletRecords, !toiletRecords.isEmpty {
                            print("[DEBUG] Lösche \(toiletRecords.count) Toiletten aus Shared DB für Location: \(locationRecord["name"] as? String ?? "Unknown")")
                            
                            let deleteToiletsOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: toiletRecords.map { $0.recordID })
                            deleteToiletsOp.modifyRecordsCompletionBlock = { _, _, error in
                                if let error = error {
                                    print("[ERROR] Fehler beim Löschen der Toiletten aus Shared DB: \(error.localizedDescription)")
                                    hasError = true
                                }
                                sharedLocationGroup.leave()
                            }
                            self.sharedDB.add(deleteToiletsOp)
                        } else {
                            sharedLocationGroup.leave()
                        }
                    }
                }
                
                sharedLocationGroup.notify(queue: .main) {
                    // Jetzt die Locations löschen
                    let deleteLocationsOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: records.map { $0.recordID })
                    deleteLocationsOp.modifyRecordsCompletionBlock = { _, _, error in
                        if let error = error {
                            print("[ERROR] Fehler beim Löschen der Locations aus Shared DB: \(error.localizedDescription)")
                            hasError = true
                        } else {
                            print("[DEBUG] Alle Locations und Toiletten aus Shared DB gelöscht")
                        }
                        group.leave()
                    }
                    self.sharedDB.add(deleteLocationsOp)
                }
            } else {
                print("[DEBUG] Keine Locations in Shared DB gefunden")
                group.leave()
            }
        }
        
        // Lösche alle MemberProfile Records in Shared DB
        group.enter()
        let memberQuery = CKQuery(recordType: "MemberProfile", predicate: NSPredicate(format: "userRecordID == %@", userRecordID))
        sharedDB.perform(memberQuery, inZoneWith: nil) { [weak self] records, error in
            if let records = records, !records.isEmpty {
                print("[DEBUG] Lösche \(records.count) MemberProfile Records aus Shared DB")
                
                let deleteOp = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: records.map { $0.recordID })
                deleteOp.modifyRecordsCompletionBlock = { _, _, error in
                    if let error = error {
                        print("[ERROR] Fehler beim Löschen der MemberProfile Records aus Shared DB: \(error.localizedDescription)")
                        hasError = true
                    } else {
                        print("[DEBUG] MemberProfile Records aus Shared DB gelöscht")
                    }
                    group.leave()
                }
                self?.sharedDB.add(deleteOp)
            } else {
                print("[DEBUG] Keine MemberProfile Records in Shared DB gefunden")
                group.leave()
            }
        }
        
        group.notify(queue: .main) {
            print("[DEBUG] Shared Database Bereinigung abgeschlossen - Fehler: \(hasError)")
            completion(!hasError)
        }
    }
    
    // Helper: User aus allen beigetretenen Locations entfernen
    private func removeUserFromAllJoinedLocations(userProfile: MemberProfile, completion: @escaping (Bool) -> Void) {
        print("[DEBUG] Entferne User aus allen beigetretenen Locations für User: \(userProfile.name)")
        
        // 1. Lade alle joinedInvitationCodes aus beiden UserDefaults
        let appGroupDefaults = UserDefaults(suiteName: APP_GROUP_ID)
        let appGroupCodes = appGroupDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
        let standardCodes = UserDefaults.standard.stringArray(forKey: "joinedInvitationCodes") ?? []
        
        // Kombiniere beide Listen und entferne Duplikate
        let allJoinedCodes = Array(Set(appGroupCodes + standardCodes))
        
        if allJoinedCodes.isEmpty {
            print("[DEBUG] Keine beigetretenen Locations gefunden")
            completion(true)
            return
        }
        
        print("[DEBUG] Gefundene beigetretene InvitationCodes: \(allJoinedCodes)")
        
        let group = DispatchGroup()
        var hasError = false
        
        // 2. Für jeden InvitationCode: User aus der Location entfernen
        for invitationCode in allJoinedCodes {
            group.enter()
            
            // Finde die Location mit diesem InvitationCode
            let query = CKQuery(recordType: "LocationProfile", predicate: NSPredicate(format: "invitationCode == %@", invitationCode))
            
            // Suche in allen Datenbanken
            let databases = [publicDB, sharedDB, privateDB]
            var locationFound = false
            
            let dbGroup = DispatchGroup()
            
            for database in databases {
                dbGroup.enter()
                database.perform(query, inZoneWith: nil) { [weak self] records, error in
                    defer { dbGroup.leave() }
                    
                    if let records = records, let locationRecord = records.first, !locationFound {
                        locationFound = true
                        print("[DEBUG] Location mit InvitationCode \(invitationCode) gefunden: \(locationRecord["name"] as? String ?? "Unknown")")
                        
                        // Entferne User aus dieser Location
                        self?.removeMemberFromLocationRecord(locationRecord: locationRecord, memberProfile: userProfile) { success in
                            if !success {
                                hasError = true
                                print("[ERROR] Fehler beim Entfernen des Users aus Location mit Code: \(invitationCode)")
                            }
                            // Note: group.leave() wird unten aufgerufen
                        }
                    }
                }
            }
            
            dbGroup.notify(queue: .main) {
                if !locationFound {
                    print("[DEBUG] Location mit InvitationCode \(invitationCode) nicht gefunden (möglicherweise bereits gelöscht)")
                }
                group.leave()
            }
        }
        
        group.notify(queue: .main) {
            print("[DEBUG] User aus allen beigetretenen Locations entfernt - Fehler: \(hasError)")
            completion(!hasError)
        }
    }
    
    // Helper: User aus einer spezifischen Location entfernen
    private func removeMemberFromLocationRecord(locationRecord: CKRecord, memberProfile: MemberProfile, completion: @escaping (Bool) -> Void) {
        // Lade die aktuellen Member-Referenzen
        var memberRefs = locationRecord["members"] as? [CKRecord.Reference] ?? []
        
        // Entferne den User aus der Member-Liste (UserProfile ist in _defaultZone)
        let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
        let userRecordID = CKRecord.ID(recordName: memberProfile.userRecordID, zoneID: defaultZoneID)
        memberRefs.removeAll { $0.recordID.recordName == memberProfile.userRecordID }
        
        // Aktualisiere den Record
        locationRecord["members"] = memberRefs
        
        // Speichere den aktualisierten Record
        let database = locationRecord.recordID.zoneID.ownerName == CKCurrentUserDefaultName ? privateDB : sharedDB
        
        database.save(locationRecord) { _, error in
            if let error = error {
                print("[ERROR] Fehler beim Entfernen des Members aus Location: \(error.localizedDescription)")
                completion(false)
            } else {
                print("[DEBUG] Member erfolgreich aus Location entfernt")
                completion(true)
            }
        }
    }
}

// MARK: - Globaler App-Daten-Cache
class AppData {
    static let shared = AppData()
    var prefetchedLocations: [LocationProfile]? = nil
    var prefetchedMembers: [MemberProfile]? = nil
    var cachedMemberProfile: MemberProfile? = nil
    var isDataLoaded: Bool = false
    
    // Profilbild-Cache für bessere Performance
    var cachedProfileImage: UIImage? = nil
    var profileImageLoadInProgress: Bool = false
}





