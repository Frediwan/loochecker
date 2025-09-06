import SwiftUI
import CloudKit

struct ProfileView: View {
    @State private var nickname: String = ""
    @State private var showLocationNameOverlay = false
    @State private var selectedLocationForEdit: LocationProfile? = nil
    @State private var showError: Bool = false
    @State private var errorMessage: String = ""
    @State private var showAddLocation = false
    @State private var newLocationName = ""
    @State private var isSavingLocation = false
    @State private var showLocationSuccess = false
    @State private var allLocations: [LocationProfile] = [] // TODO: zukünftig durch MainViewModel ersetzen
    @State private var selectedLocation: LocationProfile? = nil
    @State private var isLoading = true
    @State private var navigateToToiletsView: LocationProfile? = nil
    @State private var showDeleteAlert: Bool = false
    @State private var locationToDelete: LocationProfile? = nil
    @State private var showJoinLocationSheet: Bool = false
    @State private var editingLocation: LocationProfile? = nil
    @State private var editingLocationName: String = ""
    @State private var showDeleteProfileAlert: Bool = false

    @Binding var shouldShowStartView: Bool
    @AppStorage("selectedTab") private var selectedTab: Int = 0
    @Environment(\.dismiss) private var dismiss
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    private let preloadedProfile: MemberProfile?
    private let preloadedLocations: [LocationProfile]
    
    init(shouldShowStartView: Binding<Bool>, preloadedProfile: MemberProfile? = nil, preloadedLocations: [LocationProfile] = []) {
        _shouldShowStartView = shouldShowStartView
        self.preloadedProfile = preloadedProfile
        self.preloadedLocations = preloadedLocations
    }
    
    var body: some View {
        mainContent
            .background(backgroundGradient)
            .navigationTitle("Profil")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(ProfileViewModifiers(
                showError: $showError,
                errorMessage: errorMessage,
                showDeleteProfileAlert: $showDeleteProfileAlert,
                showDeleteAlert: $showDeleteAlert,
                locationToDelete: $locationToDelete,
                allLocations: $allLocations,
                deleteProfile: deleteProfile
            ))
        .sheet(item: $editingLocation) { location in
            LocationNameOverlayView(
                name: Binding(
                    get: { editingLocationName },
                    set: { editingLocationName = $0 }
                ),
                isPresented: Binding(
                    get: { editingLocation != nil },
                    set: { if !$0 { editingLocation = nil } }
                ),
                onSave: { newName in
                    saveLocationNameInProfile(location: location, newName: newName)
                },
                existingNames: allLocations.map { $0.name }
            )
        }
        .sheet(item: $selectedLocation) { location in
            LocationDetailSheet(location: location, mainViewModel: MainViewModel(), onUpdate: { updated in
                loadLocations()
            })
        }
        .sheet(item: $navigateToToiletsView) { location in
            ToiletsView(location: location, mainViewModel: MainViewModel())
        }
        .sheet(isPresented: $showJoinLocationSheet) {
            JoinLocationView(mainViewModel: nil) // Optional: MainViewModel hier einspeisen, falls verfügbar
        }

        .fullScreenCover(isPresented: $shouldShowStartView) {
            NavigationStack {
                StartView()
            }
        }
        .onAppear {
            // Verwende vorladene Profildaten, falls verfügbar
            if let profile = preloadedProfile {
                self.nickname = profile.name
                print("[DEBUG] ProfileView: Verwende vorladene Profildaten: \(profile.name)")
            } else if let cachedProfile = AppData.shared.cachedMemberProfile {
                self.nickname = cachedProfile.name
                print("[DEBUG] ProfileView: Verwende vorladene Profildaten aus AppData: \(cachedProfile.name)")
            } else {
                // Lade immer die aktuellen Profildaten
                loadNickname()
            }
            
            // Verwende vorladene Standorte, falls verfügbar
            if !preloadedLocations.isEmpty {
                self.allLocations = preloadedLocations
                self.isLoading = false
                print("[DEBUG] ProfileView: Verwende vorladene Standorte: \(preloadedLocations.count)")
            } else if let cachedLocations = AppData.shared.prefetchedLocations {
                // Verwende vorladene Daten aus AppData für sofortige Anzeige
                let nickname = self.nickname.isEmpty ? (UserDefaults.standard.string(forKey: "nickname") ?? "") : self.nickname
                let myLocations = cachedLocations.filter { $0.owner?.name == nickname }
                self.allLocations = myLocations
                self.isLoading = false
                print("[DEBUG] ProfileView: Verwende vorladene Standorte aus AppData: \(myLocations.count) eigene Locations")
                
                // Lade dann im Hintergrund die aktuellen Daten
                loadLocations()
            } else {
                // Lade die aktuellen Daten für das Profil
                loadLocations()
            }
        }
        .onChange(of: editingLocation) { newValue in
            if let loc = newValue {
                editingLocationName = loc.name
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadLocationsAndToilets)) { _ in
            print("[DEBUG] ProfileView: Empfange reloadLocationsAndToilets Benachrichtigung")
            // Lade immer die aktuellen Daten und aktualisiere auch die vorladene Daten
            loadLocations()
            // Aktualisiere auch die vorladene Daten in AppData
            updatePrefetchedData()
        }
    }
    
    // MARK: - View Components
    private var nicknameSection: some View {
        HStack {
            if isLoading && preloadedProfile == nil && AppData.shared.cachedMemberProfile == nil {
                ProgressView("Lade Profil...")
                    .font(.title)
                    .bold()
            } else {
                Text(nickname.isEmpty ? "Kein Nickname" : nickname)
                    .font(.title)
                    .bold()
            }
        }
        .padding()
    }
    
    private var mainContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                nicknameSection
                addLocationSection
                locationsListSection
                deleteProfileButton
                Spacer(minLength: 40)
            }
            .padding(.top)
        }
    }
    
    private var backgroundGradient: some View {
        LinearGradient(
            gradient: Gradient(colors: [
                Color("bg-color"),  // bg-color oben
                Color.white        // Weiß unten
            ]),
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
    
    private var deleteProfileButton: some View {
        Button(action: {
            showDeleteProfileAlert = true
        }) {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .foregroundColor(.red.opacity(0.8))
                Text("Gesamtes Profil löschen")
                    .font(.footnote)
                    .foregroundColor(.red.opacity(0.8))
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 16)
        }
        .padding(.top, 20)
    }
}

// MARK: - ViewModifier für ProfileView
struct ProfileViewModifiers: ViewModifier {
    @Binding var showError: Bool
    let errorMessage: String
    @Binding var showDeleteProfileAlert: Bool
    @Binding var showDeleteAlert: Bool
    @Binding var locationToDelete: LocationProfile?
    @Binding var allLocations: [LocationProfile]
    let deleteProfile: () -> Void
    
    func body(content: Content) -> some View {
        content
            .alert("Fehler", isPresented: $showError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .alert("Profil löschen?", isPresented: $showDeleteProfileAlert) {
                Button("Abbrechen", role: .cancel) { }
                Button("Löschen", role: .destructive) {
                    deleteProfile()
                }
            } message: {
                Text("ACHTUNG: Diese Aktion kann nicht rückgängig gemacht werden! Alle deine Standorte, Toiletten und Mitgliedschaften werden unwiderruflich gelöscht.")
            }
            .alert("Standort löschen?", isPresented: $showDeleteAlert) {
                Button("Abbrechen", role: .cancel) {
                    locationToDelete = nil
                }
                Button("Löschen", role: .destructive) {
                    if let location = locationToDelete {
                        CloudKitManager.shared.deleteLocationAndToilets(location: location) { success in
                            DispatchQueue.main.async {
                                if success {
                                    allLocations.removeAll { $0.id == location.id }
                                } else {
                                    // Fehlerbehandlung hier
                                }
                                locationToDelete = nil
                            }
                        }
                    }
                }
            } message: {
                Text("Beim Löschen werden auch alle mit diesem Standort verknüpften Toiletten entfernt. Bist du sicher?")
            }
    }
}

// MARK: - ProfileView Fortsetzung
extension ProfileView {
    private var addLocationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Neuen Standort hinzufügen")
                .font(.headline)
            TextField("Name des Standorts", text: $newLocationName)
                .padding(8)
                .background(Color.white)
                .cornerRadius(8)
                .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
            if allLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased()) && !newLocationName.isEmpty {
                Text("Ein Standort mit diesem Namen existiert bereits.")
                    .foregroundColor(.red)
            }
            Button(action: {
                guard !newLocationName.isEmpty && !allLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased()) else { return }
                isSavingLocation = true
                let invitationCode = randomInvitationCode()
                
                // Erstelle ein MemberProfile für den Besitzer
                let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                let ownerMember = MemberProfile(
                    id: userRecordID,
                    name: nickname,
                    userRecordID: userRecordID
                )
                
                let location = LocationProfile(
                    id: UUID().uuidString,
                    name: newLocationName,
                    adress: "",
                    icon: nil,
                    isOwn: true,
                    isShared: false, // Neue Locations sind standardmäßig nicht geteilt
                    owner: ownerMember,
                    members: [ownerMember],  // Der Besitzer wird direkt als Member hinzugefügt
                    toilets: [],
                    recordID: nil,
                    invitationCode: invitationCode
                )
                
                print("Starting to save location: \(location.name)")
                CloudKitManager.shared.saveLocation(location) { success in
                    DispatchQueue.main.async {
                        isSavingLocation = false
                        if success {
                            showLocationSuccess = true
                            newLocationName = ""
                            self.allLocations.append(location)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                loadLocations()
                            }
                        } else {
                            errorMessage = "Fehler beim Speichern des Standorts."
                            showError = true
                        }
                    }
                }
            }) {
                if isSavingLocation {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Standort speichern")
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(newLocationName.isEmpty || allLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased()) ? Color.gray : Color.black)
                        .cornerRadius(12)
                }
            }
            .disabled(newLocationName.isEmpty || isSavingLocation || allLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased()))
            if showLocationSuccess {
                Text("Standort erfolgreich gespeichert!")
                    .foregroundColor(.green)
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(12)
        .shadow(color: Color.black.opacity(0.05), radius: 3, x: 0, y: 2)
        .padding(.horizontal)
    }
    
    var locationsListSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                myLocationsSection
                participatingLocationsSection
            }
        }
    }
    
    private var myLocationsSection: some View {
        let myLocations = allLocations.filter { location in
            let isOwner = location.owner?.name == nickname
            print("[DEBUG] Location \(location.name): owner=\(location.owner?.name ?? "nil"), nickname=\(nickname), isOwner=\(isOwner)")
            return isOwner
        }
        
        return Group {
            if !myLocations.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Meine Standorte")
                        .font(.title2.bold())
                        .padding(.horizontal)
                    
                    ForEach(myLocations) { location in
                        locationCard(for: location)
                            .id(location.id + location.name)
                    }
                }
                .padding()
                .background(Color.white)
                .cornerRadius(12)
                .shadow(color: Color.black.opacity(0.05), radius: 3, x: 0, y: 2)
                .padding(.horizontal)
            }
        }
    }
    
    private var participatingLocationsSection: some View {
        let participatingLocations = allLocations.filter { location in
            location.owner?.name != nickname && location.members.contains(where: { $0.name == nickname })
        }
        
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Beigetretene Standorte")
                    .font(.title2.bold())
                Spacer()
                Button(action: { showJoinLocationSheet = true }) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                }
            }
            .padding(.horizontal)
            
            if participatingLocations.isEmpty {
                Text("Du bist noch keinem Standort beigetreten.")
                    .foregroundColor(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(participatingLocations) { location in
                    locationCard(for: location)
                        .id(location.id + location.name)
                }
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(12)
        .shadow(color: Color.black.opacity(0.05), radius: 3, x: 0, y: 2)
        .padding(.horizontal)
    }
    
    @ViewBuilder
    private func locationCard(for location: LocationProfile) -> some View {
        let isJoined = location.owner?.name != nickname
        
        return VStack(alignment: .leading) {
            HStack(spacing: 8) {
                Text(location.name)
                    .font(.title3)
                    .bold()
                if !isJoined {
                    Button(action: {
                        editingLocation = location
                    }) {
                        Image(systemName: "pencil")
                            .foregroundColor(.blue)
                    }
                }
                Spacer()
            }
            
            HStack {
                if !isJoined {
                    Text("Code: \(location.invitationCode)")
                        .foregroundColor(.gray)
                    Button(action: {
                        UIPasteboard.general.string = location.invitationCode
                    }) {
                        Image(systemName: "doc.on.doc")
                    }
                }
                Spacer()
                if !isJoined {
                    Button(action: {
                        locationToDelete = location
                        showDeleteAlert = true
                    }) {
                        Image(systemName: "trash")
                            .foregroundColor(.red)
                    }
                } else {
                    Button(action: {
                        // Member-Referenz aus CloudKit entfernen
                        CloudKitManager.shared.removeMemberFromLocation(location: location) { success in
                            if success {
                                // Einladungscode aus UserDefaults entfernen
                                if var codes = userDefaults?.stringArray(forKey: "joinedInvitationCodes") {
                                    codes.removeAll { $0 == location.invitationCode }
                                    userDefaults?.set(codes, forKey: "joinedInvitationCodes")
                                    userDefaults?.synchronize()
                                }
                                // Location aus der Liste entfernen
                                allLocations.removeAll { $0.id == location.id }
                            } else {
                                errorMessage = "Fehler beim Verlassen des Standorts"
                                showError = true
                            }
                        }
                    }) {
                        Image(systemName: "person.fill.xmark")
                            .foregroundColor(.red)
                    }
                }
            }
            
            if !isJoined {
                Button(action: {
                    navigateToToiletsView = location
                }) {
                    Text("Toiletten verwalten")
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                        .background(Color.blue)
                        .cornerRadius(8)
                }
                .frame(width: 190)
                .padding(.leading, -7)
            }
        }
        .padding()
        .background(isJoined ? Color.purple.opacity(0.15) : Color(.systemGray6))
        .cornerRadius(12)
    }
    
    private func loadNickname() {
        isLoading = true
        
        // Lade immer aus CloudKit als Quelle der Wahrheit
        CloudKitManager.shared.fetchCurrentUserProfile { profile in
            DispatchQueue.main.async {
                if let profile = profile {
                    self.nickname = profile.name
                    // Speichere in UserDefaults für Konsistenz
                    UserDefaults.standard.set(profile.name, forKey: "nickname")
                    
                    // Aktualisiere die vorladene Profildaten
                    AppData.shared.cachedMemberProfile = profile
                    print("[DEBUG] ProfileView: Vorladene Profildaten aktualisiert: \(profile.name)")
                } else {
                    self.nickname = ""
                    AppData.shared.cachedMemberProfile = nil
                }
                self.isLoading = false
            }
        }
    }
    
    // Hilfsfunktion für Einladungscode
    func randomInvitationCode(length: Int = 6) -> String {
        let chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        return String((0..<length).map { _ in chars.randomElement()! })
    }
    

    
    // Hilfsfunktion zum Laden der Locations
    private func loadLocations() {
        print("[DEBUG] ProfileView: Lade aktuelle Locations aus CloudKit")
        
        // Eigene Locations laden
        CloudKitManager.shared.fetchLocations { locations in
            DispatchQueue.main.async {
                let myLocations = locations.filter { $0.owner?.name == self.nickname }
                
                // Beigetretene Locations laden
                let joinedCodes = self.userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                print("[DEBUG] ProfileView: Aktuelle joinedInvitationCodes: ", joinedCodes)
                
                if !joinedCodes.isEmpty {
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                        DispatchQueue.main.async {
                            // Füge beigetretene Locations zur Liste hinzu (ohne Duplikate)
                            let filteredJoined = joinedLocations.filter { joined in
                                joined.owner?.name != self.nickname && !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                            }
                            print("[DEBUG] ProfileView: Geladene beigetretene Locations: ", filteredJoined.map { "\($0.name) (\($0.invitationCode)), Toiletten: \($0.toilets.count)" })
                            
                            // Aktualisiere die Liste atomar
                            self.allLocations = myLocations + filteredJoined
                            print("[DEBUG] ProfileView: Locations aktualisiert: \(self.allLocations.count) Locations")
                        }
                    }
                } else {
                    // Wenn keine beigetretenen Locations, zeige nur eigene an
                    self.allLocations = myLocations
                    print("[DEBUG] ProfileView: Locations aktualisiert: \(self.allLocations.count) eigene Locations")
                }
            }
        }
    }
    
    private func updatePrefetchedData() {
        print("[DEBUG] ProfileView: Aktualisiere vorladene Daten")
        
        // Lade alle Locations und aktualisiere AppData
        CloudKitManager.shared.fetchLocations { locations in
            AppData.shared.prefetchedLocations = locations
            print("[DEBUG] ProfileView: Vorladene Locations aktualisiert: \(locations.count)")
            
            // Lade auch alle User-Locations für das Profil
            let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
            let myLocations = locations.filter { $0.owner?.name == nickname }
            
            // Lade beigetretene Locations
            let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
            let joinedCodes = userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
            
            if !joinedCodes.isEmpty {
                CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                    let filteredJoined = joinedLocations.filter { joined in
                        joined.owner?.name != nickname && !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                    }
                    let allUserLocations = myLocations + filteredJoined
                    AppData.shared.prefetchedMembers = allUserLocations.flatMap { $0.members }
                    print("[DEBUG] ProfileView: Vorladene User-Locations aktualisiert: \(allUserLocations.count)")
                }
            } else {
                AppData.shared.prefetchedMembers = myLocations.flatMap { $0.members }
                print("[DEBUG] ProfileView: Vorladene eigene Locations aktualisiert: \(myLocations.count)")
            }
        }
    }
    
    private func saveLocationNameInProfile(location: LocationProfile, newName: String) {
        let trimmedName = newName.trimmingCharacters(in: .whitespaces)
        
        // Validierung
        guard !trimmedName.isEmpty else {
            errorMessage = "Der Standortname darf nicht leer sein."
            showError = true
            return
        }
        
        guard trimmedName.count >= 2 else {
            errorMessage = "Der Standortname muss mindestens 2 Zeichen lang sein."
            showError = true
            return
        }
        
        guard trimmedName.count <= 50 else {
            errorMessage = "Der Standortname darf maximal 50 Zeichen lang sein."
            showError = true
            return
        }
        
        // Prüfe ob der Name bereits existiert (case-insensitive)
        let existingLocation = allLocations.first { 
            $0.name.lowercased() == trimmedName.lowercased() && $0.id != location.id 
        }
        if existingLocation != nil {
            errorMessage = "Ein Standort mit diesem Namen existiert bereits."
            showError = true
            return
        }
        
        // CloudKit-Speicherung
        var updated = location
        updated.name = trimmedName
        
        CloudKitManager.shared.saveLocation(updated) { success in
            DispatchQueue.main.async {
                if success {
                    // Aktualisiere lokale Daten
                    if let index = self.allLocations.firstIndex(where: { $0.id == location.id }) {
                        self.allLocations[index] = updated
                    }
                    
                    // Benachrichtige andere Views
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    self.errorMessage = "Fehler beim Aktualisieren des Standortnamens."
                    self.showError = true
                }
            }
        }
    }
    
    private func deleteProfile() {
        isLoading = true
        print("[DEBUG] Starte Löschvorgang für Profil mit Nickname:", nickname)
        
        // 1. Prüfe zuerst, ob Locations existieren
        let ownLocations = allLocations.filter { $0.owner?.name == nickname }
        print("[DEBUG] Gefundene eigene Locations:", ownLocations.map { "\($0.name) (ID: \($0.id))" })
        
        let group = DispatchGroup()
        
        // 2. Lösche alle Toiletten und Locations
        if !ownLocations.isEmpty {
            print("[DEBUG] Beginne mit dem Löschen der Locations und zugehörigen Toiletten")
            
            for location in ownLocations {
                group.enter()
                print("[DEBUG] Lösche Location:", location.name)
                
                // Lösche erst die Toiletten
                print("[DEBUG] Anzahl der Toiletten in Location \(location.name):", location.toilets.count)
                
                CloudKitManager.shared.deleteLocationAndToilets(location: location) { success in
                    DispatchQueue.main.async {
                        if success {
                            print("[DEBUG] Location \(location.name) und zugehörige Toiletten erfolgreich gelöscht")
                        } else {
                            print("[DEBUG] FEHLER: Konnte Location \(location.name) oder Toiletten nicht löschen")
                            self.errorMessage = "Fehler beim Löschen der Location \(location.name)"
                            self.showError = true
                        }
                        group.leave()
                    }
                }
            }
        } else {
            print("[DEBUG] Keine eigenen Locations gefunden, fahre mit Profilöschung fort")
        }
        
        // 3. Nach dem Löschen aller Locations und Toiletten, lösche das Profil
        group.notify(queue: .main) {
            print("[DEBUG] Alle Locations und Toiletten wurden bearbeitet, lösche nun das Profil")
            
            CloudKitManager.shared.fetchCurrentUserProfile { profile in
                if let profile = profile {
                    print("[DEBUG] Gefundenes Profil:", profile.name)
                    
                    CKContainer.default().publicCloudDatabase.delete(withRecordID: profile.recordID!) { _, error in
                        DispatchQueue.main.async {
                            if let error = error {
                                print("[DEBUG] FEHLER beim Löschen des Profils:", error.localizedDescription)
                                self.errorMessage = "Fehler beim Löschen des Profils: \(error.localizedDescription)"
                                self.showError = true
                                self.isLoading = false
                            } else {
                                print("[DEBUG] Profil erfolgreich aus CloudKit gelöscht")
                                
                                // 4. Lösche lokale Daten
                                print("[DEBUG] Lösche lokale Daten")
                                UserDefaults.standard.removeObject(forKey: "nickname")
                                UserDefaults.standard.removeObject(forKey: "userRecordID")
                                self.userDefaults?.removeObject(forKey: "joinedInvitationCodes")
                                
                                // 5. Setze App-Status zurück
                                print("[DEBUG] Setze App-Status zurück")
                                self.selectedTab = 0
                                
                                // 6. Benachrichtige andere Views und invalidieren Cache
                                print("[DEBUG] Sende Benachrichtigung zum Neuladen")
                                NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                                
                                // Cache invalidieren
                                CloudKitManager.shared.clearCache()
                                
                                // View neu laden
                                self.allLocations = []
                                self.loadLocations()
                                
                                // 7. Starte App neu
                                print("[DEBUG] Navigiere zur StartView")
                                self.shouldShowStartView = true
                                self.isLoading = false
                            }
                        }
                    }
                } else {
                    print("[DEBUG] Kein Profil in CloudKit gefunden, lösche nur lokale Daten")
                    DispatchQueue.main.async {
                        UserDefaults.standard.removeObject(forKey: "nickname")
                        UserDefaults.standard.removeObject(forKey: "userRecordID")
                        self.userDefaults?.removeObject(forKey: "joinedInvitationCodes")
                        
                        self.selectedTab = 0
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                        self.shouldShowStartView = true
                        self.isLoading = false
                    }
                }
            }
        }
    }
}