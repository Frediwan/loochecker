import SwiftUI
import Combine

@MainActor
class MainViewModel: ObservableObject {
    @Published var locations: [LocationProfile] = []
    @Published var toilets: [Toilet] = []
    @Published var members: [MemberProfile] = []
    @Published var isLoading: Bool = false
    @Published var currentUserProfile: MemberProfile? = nil
    @Published var allUserLocations: [LocationProfile] = [] // Alle Standorte des Benutzers (eigene + beigetretene)
    @AppStorage("nickname") private var nickname: String = ""
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    private var refreshTimer: AnyCancellable?
    private var lastLoadTime: Date = Date.distantPast
    
    init() {
        print("[DEBUG] MainViewModel: Initialisiert mit Nickname: '\(self.nickname)'")
        
        // Verwende vorladene Daten, falls verfügbar
        if AppData.shared.isDataLoaded {
            print("[DEBUG] MainViewModel: Daten sind bereits geladen")
            if let cached = AppData.shared.prefetchedLocations {
                print("[DEBUG] MainViewModel: Verwende vorladene Locations: \(cached.count)")
                self.handleLocations(cached)
            }
            self.isLoading = false // Kein Lade-Spinner, da Daten bereits da sind
        } else if let cached = AppData.shared.prefetchedLocations {
            // Fallback: Wenn Locations vorladene sind, aber isDataLoaded noch nicht gesetzt ist
            print("[DEBUG] MainViewModel: Verwende vorladene Locations (Fallback): \(cached.count)")
            self.handleLocations(cached)
            self.isLoading = false
        } else {
            self.isLoading = true
        }
        
        // Verwende vorladene Profildaten, falls verfügbar
        if let cachedProfile = AppData.shared.cachedMemberProfile {
            print("[DEBUG] MainViewModel: Verwende vorladene Profildaten: \(cachedProfile.name)")
            self.currentUserProfile = cachedProfile
            // Aktualisiere auch den Nickname, falls er sich geändert hat
            if self.nickname != cachedProfile.name {
                self.nickname = cachedProfile.name
                UserDefaults.standard.set(cachedProfile.name, forKey: "nickname")
                print("[DEBUG] MainViewModel: Nickname aktualisiert: \(cachedProfile.name)")
            }
        }
        
        // Lade dann im Hintergrund die aktuellen Daten (falls noch nicht vorladene)
        if AppData.shared.prefetchedLocations == nil {
            loadData()
        }
        
        // Lade das Benutzerprofil vor (falls noch nicht vorladene)
        if AppData.shared.cachedMemberProfile == nil {
            loadUserProfile()
        }
        
        // Lade alle Standorte des Benutzers vor
        loadAllUserLocations()
        
        // Registriere für Notifications
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReloadNotification),
            name: .reloadLocationsAndToilets,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            forName: .resetAppStorageNickname,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            print("[DEBUG] 🧠 MainViewModel: Empfange resetAppStorageNickname Notification")
            print("[DEBUG] 🧠 MainViewModel: Nickname vor Reset: '\(self?.nickname ?? "")'")
            self?.nickname = ""
            print("[DEBUG] 🧠 MainViewModel: Nickname nach Reset: '\(self?.nickname ?? "")'")
        }

        // Fallback: Polling, falls Push/Subscriptions ausbleiben (nur leichtgewichtig)
        startAutoRefreshTimer()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        refreshTimer?.cancel()
    }
    
    @objc private func handleReloadNotification() {
        print("[DEBUG] MainViewModel: Reload-Benachrichtigung empfangen")
        loadData(useCache: false) // WICHTIG: Verwende frische Daten nach Update
    }

    private func startAutoRefreshTimer() {
        refreshTimer?.cancel()
        refreshTimer = Timer.publish(every: 10, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self else { return }
                print("[DEBUG] MainViewModel: Auto-Refresh Tick")
                self.loadData(useCache: false) // Verwende frische Daten, nicht den alten Cache
            }
    }
    
    func loadData() {
        loadData(useCache: true)
    }
    
    func loadData(useCache: Bool) {
        // Verhindere zu häufige loadData Aufrufe (mindestens 1 Sekunde zwischen Aufrufen)
        let now = Date()
        if now.timeIntervalSince(lastLoadTime) < 1.0 {
            print("[DEBUG] MainViewModel: loadData zu häufig aufgerufen - überspringe Aufruf (useCache: \(useCache))")
            return
        }
        
        lastLoadTime = now
        print("[DEBUG] MainViewModel: Starte Laden der Daten mit Nickname: '\(self.nickname)' (useCache: \(useCache))")
        
        // Wenn wir keine gecachten Daten haben und keine vorladene Daten, zeigen wir den Ladeindikator
        if self.locations.isEmpty && AppData.shared.prefetchedLocations == nil {
            self.isLoading = true
        }
        
        // Eigene Locations laden
        CloudKitManager.shared.fetchLocations(useCache: useCache) { [weak self] fetchedLocations in
            guard let self = self else { 
                print("[DEBUG] MainViewModel: self ist nil - überspringe")
                return 
            }
            
            print("[DEBUG] MainViewModel: Empfange \(fetchedLocations.count) Locations vom CloudKitManager")
            if let firstLocation = fetchedLocations.first {
                print("[DEBUG] MainViewModel: Erste Location: \(firstLocation.name) mit \(firstLocation.toilets.count) Toiletten")
                if let firstToilet = firstLocation.toilets.first {
                    print("[DEBUG] MainViewModel: Erste Toilette: \(firstToilet.name) - isAvailable: \(firstToilet.isAvailable), paperINT: \(firstToilet.paperINT), soapINT: \(firstToilet.soapINT)")
                }
            }
            
            DispatchQueue.main.async {
                let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                let myLocations = fetchedLocations.filter { location in
                    // Verwende die isOwn Eigenschaft der LocationProfile
                    let isOwner = location.isOwn
                    print("[DEBUG] MainViewModel: Location \(location.name): owner=\(location.owner?.name ?? "nil"), userRecordID=\(location.owner?.userRecordID ?? "nil"), nickname=\(self.nickname), userRecordID=\(userRecordID), isOwn=\(location.isOwn), isOwner=\(isOwner)")
                    return isOwner
                }
                
                print("[DEBUG] MainViewModel: Eigene Locations gefunden: \(myLocations.count)")
                
                // Lade beigetretene Locations (invitationCodes) UND geteilte Locations (UserProfile.joinedLocationRefs)
                let joinedCodes = self.userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                print("[DEBUG] MainViewModel: Beigetretene Codes: \(joinedCodes)")
                
                // Lade beigetretene Locations über invitationCodes
                if !joinedCodes.isEmpty {
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                        DispatchQueue.main.async {
                            // Lade zusätzlich geteilte Locations über UserProfile.joinedLocationRefs
                            CloudKitManager.shared.fetchJoinedLocations { sharedLocations in
                                DispatchQueue.main.async {
                                    // Kombiniere alle Locations
                                    let filteredJoined = joinedLocations.filter { joined in
                                        (joined.owner?.name != self.nickname && joined.owner?.userRecordID != userRecordID) && 
                                        !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                                    }
                                    
                                    let filteredShared = sharedLocations.filter { shared in
                                        !myLocations.contains(where: { myLoc in myLoc.id == shared.id }) &&
                                        !filteredJoined.contains(where: { joined in joined.id == shared.id })
                                    }
                                    
                                    print("[DEBUG] MainViewModel: Beigetretene Locations: \(filteredJoined.count), Geteilte Locations: \(filteredShared.count)")
                                    
                                    let allLocations = myLocations + filteredJoined + filteredShared
                                    self.handleLocations(allLocations)
                                    self.isLoading = false
                                }
                            }
                        }
                    }
                } else {
                    // Nur geteilte Locations laden (falls keine invitationCodes vorhanden)
                    CloudKitManager.shared.fetchJoinedLocations { sharedLocations in
                        DispatchQueue.main.async {
                            let filteredShared = sharedLocations.filter { shared in
                                !myLocations.contains(where: { myLoc in myLoc.id == shared.id })
                            }
                            
                            print("[DEBUG] MainViewModel: Geteilte Locations: \(filteredShared.count)")
                            
                            let allLocations = myLocations + filteredShared
                            self.handleLocations(allLocations)
                            self.isLoading = false
                        }
                    }
                }
            }
        }
    }
    
    private func handleLocations(_ fetchedLocations: [LocationProfile]) {
        print("[DEBUG] MainViewModel: Verarbeite \(fetchedLocations.count) Locations")
        
        // Debug: Zeige Toiletten für jede Location
        for location in fetchedLocations {
            print("[DEBUG] MainViewModel: Location '\(location.name)' hat \(location.toilets.count) Toiletten")
            for toilet in location.toilets {
                print("[DEBUG] MainViewModel: - Toilette: \(toilet.name) (ID: \(toilet.id))")
            }
        }
        
        // Extrahiere alle Toiletten aus den Locations
        self.toilets = fetchedLocations.flatMap { $0.toilets }
        
        // KORREKT: Zeige alle Locations an, auch ohne Toiletten
        let filteredLocations = fetchedLocations
        
        // Stabile Sortierung basierend auf Location-ID, um Position der Chips zu erhalten
        let sortedLocations = filteredLocations.sorted { $0.id < $1.id }
        
        for location in sortedLocations {
            print("[DEBUG] MainViewModel: Location als Chip angezeigt: '", location.name, "' (Owner: '", location.owner?.name ?? "nil", "', Toiletten: ", location.toilets.count, ")")
        }
        
        self.locations = sortedLocations
        
        print("[DEBUG] MainViewModel: Locations geladen: Total Locations: \(fetchedLocations.count) Gefilterte Locations: \(self.locations.count) Total Toiletten: \(self.toilets.count)")
    }
    
    func updateToilet(_ toilet: Toilet) {
        // Sichere State-Updates durch DispatchQueue.main.async
        DispatchQueue.main.async {
            // Optimistisches Update: Aktualisiere zuerst die UI
            if let locationIndex = self.locations.firstIndex(where: { $0.toilets.contains(where: { $0.id == toilet.id }) }),
               let toiletIndex = self.locations[locationIndex].toilets.firstIndex(where: { $0.id == toilet.id }) {
                withAnimation {
                    self.locations[locationIndex].toilets[toiletIndex] = toilet
                    // Aktualisiere auch die flache Toiletten-Liste
                    if let flatIndex = self.toilets.firstIndex(where: { $0.id == toilet.id }) {
                        self.toilets[flatIndex] = toilet
                    }
                }
            }
            
            // WICHTIG: Aktualisiere auch allUserLocations für LocationsSettingsView
            if let locationIndex = self.allUserLocations.firstIndex(where: { $0.toilets.contains(where: { $0.id == toilet.id }) }),
               let toiletIndex = self.allUserLocations[locationIndex].toilets.firstIndex(where: { $0.id == toilet.id }) {
                withAnimation {
                    self.allUserLocations[locationIndex].toilets[toiletIndex] = toilet
                }
            }
        }
        
        // Dann in CloudKit speichern
        // Finde die Location-ID für diese Toilette
        let locationID = self.locations.first { location in
            location.toilets.contains { $0.id == toilet.id }
        }?.id ?? ""
        
        CloudKitManager.shared.updateToilet(toilet, locationID: locationID) { success in
            if success {
                print("[DEBUG] Toilette erfolgreich in CloudKit aktualisiert")
                // Kein automatisches Neuladen mehr - das optimistische Update reicht aus
                // Nur bei kritischen Änderungen oder Fehlern neu laden
            } else {
                print("[ERROR] Fehler beim Aktualisieren der Toilette in CloudKit")
                // Bei Fehler: Lade die Daten neu, um den korrekten Stand wiederherzustellen
                DispatchQueue.main.async {
                    self.loadData()
                }
            }
        }
    }
    
    func loadUserProfile() {
        print("[DEBUG] MainViewModel: Lade Benutzerprofil vor")
        CloudKitManager.shared.fetchCurrentUserProfile { [weak self] profile in
            DispatchQueue.main.async {
                self?.currentUserProfile = profile
                if let profile = profile {
                    print("[DEBUG] MainViewModel: Benutzerprofil geladen: \(profile.name)")
                    // Aktualisiere auch den Nickname in UserDefaults für Konsistenz
                    UserDefaults.standard.set(profile.name, forKey: "nickname")
                    
                    // Lade Standorte neu, da sich der Nickname geändert haben könnte
                    self?.loadAllUserLocations()
                } else {
                    print("[DEBUG] MainViewModel: Kein Benutzerprofil gefunden")
                }
            }
        }
    }
    
    func loadAllUserLocations() {
        print("[DEBUG] MainViewModel: Lade alle Benutzerstandorte vor")
        
        // Eigene Locations laden
        CloudKitManager.shared.fetchLocations(useCache: true) { [weak self] fetchedLocations in
            guard let self = self else { return }
            
            DispatchQueue.main.async {
                let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                let myLocations = fetchedLocations.filter { location in
                    // Verwende die isOwn Eigenschaft der LocationProfile
                    let isOwner = location.isOwn
                    print("[DEBUG] MainViewModel: Location \(location.name): owner=\(location.owner?.name ?? "nil"), userRecordID=\(location.owner?.userRecordID ?? "nil"), nickname=\(self.nickname), userRecordID=\(userRecordID), isOwn=\(location.isOwn), isOwner=\(isOwner)")
                    return isOwner
                }
                print("[DEBUG] MainViewModel: Eigene Standorte gefunden: \(myLocations.count)")
                
                // Beigetretene Locations laden
                let joinedCodes = self.userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                print("[DEBUG] MainViewModel: Beigetretene Codes: \(joinedCodes)")
                
                if !joinedCodes.isEmpty {
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                        DispatchQueue.main.async {
                            // Lade zusätzlich geteilte Locations über UserProfile.joinedLocationRefs
                            CloudKitManager.shared.fetchJoinedLocations { sharedLocations in
                                DispatchQueue.main.async {
                                    // Kombiniere alle Locations
                                    let filteredJoined = joinedLocations.filter { joined in
                                        (joined.owner?.name != self.nickname && joined.owner?.userRecordID != userRecordID) && 
                                        !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                                    }
                                    
                                    let filteredShared = sharedLocations.filter { shared in
                                        !myLocations.contains(where: { myLoc in myLoc.id == shared.id }) &&
                                        !filteredJoined.contains(where: { joined in joined.id == shared.id })
                                    }
                                    
                                    print("[DEBUG] MainViewModel: Beigetretene Standorte: \(filteredJoined.count), Geteilte Standorte: \(filteredShared.count)")
                                    
                                    let allLocations = myLocations + filteredJoined + filteredShared
                                    self.allUserLocations = allLocations
                                    print("[DEBUG] MainViewModel: Alle Benutzerstandorte geladen: \(allLocations.count)")
                                }
                            }
                        }
                    }
                } else {
                    // Nur geteilte Locations laden (falls keine invitationCodes vorhanden)
                    CloudKitManager.shared.fetchJoinedLocations { sharedLocations in
                        DispatchQueue.main.async {
                            let filteredShared = sharedLocations.filter { shared in
                                !myLocations.contains(where: { myLoc in myLoc.id == shared.id })
                            }
                            
                            print("[DEBUG] MainViewModel: Geteilte Standorte: \(filteredShared.count)")
                            
                            let allLocations = myLocations + filteredShared
                            self.allUserLocations = allLocations
                            print("[DEBUG] MainViewModel: Alle Benutzerstandorte geladen: \(allLocations.count)")
                        }
                    }
                }
            }
        }
    }
    
    // NEU: Sauberer Load ohne Cache, verwendet den neuen Loader
    func refreshAllUserLocations(useCache: Bool) {
        print("[DEBUG] MainViewModel: refreshAllUserLocations aufgerufen (useCache: \(useCache))")
        
        CloudKitManager.shared.loadLocationsFromAllDatabases(useCache: useCache) { [weak self] locations in
            guard let self = self else { return }
            
            DispatchQueue.main.async {
                // dedupe + sort optional
                self.allUserLocations = locations
                print("[DEBUG] MainViewModel: refreshAllUserLocations abgeschlossen - \(locations.count) Locations geladen")
            }
        }
    }
    
    // NEU: Cache invalidieren und frische Daten laden
    func invalidateCacheAndReload() {
        print("[DEBUG] MainViewModel: Cache invalidieren und frische Daten laden")
        
        // Cache invalidieren
        CloudKitManager.shared.clearCache()
        
        // Frische Daten laden - verwende loadData mit Lock-Mechanismus
        loadData(useCache: false)
    }
} 