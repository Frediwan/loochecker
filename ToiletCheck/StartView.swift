import SwiftUI
import CloudKit

struct StartView: View {
    @State private var nickname: String = ""
    @State private var input: String = ""
    @State private var showError: Bool = false
    @State private var errorMessage: String = ""
    @AppStorage("selectedTab") private var selectedTab: Int = 0
    @State private var showMain: Bool = false
    @State private var locationsExist: Bool? = nil
    @State private var profileImage: UIImage? = nil
    @State private var didPreload = false

    var body: some View {
        NavigationStack {
            if showMain {
                MainView()
            } else {
                ZStack {
                    // Hintergrund als erstes Element
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color("bg-color"),  // bg-color oben
                            Color.white        // Weiß unten
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                    
                    // Content
                    VStack(spacing: 0) {
                        Image("loochecker")
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: (UIScreen.main.bounds.height / 2) * 0.75)
                            .cornerRadius(35)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 20)
                            .padding(.top, 60)
                        
                        Spacer()
                        
                        VStack(spacing: 24) {
                            if nickname.isEmpty {
                                VStack(spacing: 8) {
                                    Text("Willkommen bei Loochecker!")
                                        .font(.title2)
                                        .bold()
                                    Text("Bitte wähle einen Nickname:")
                                        .font(.headline)
                                }
                                TextField("Nickname", text: $input)
                                    .padding()
                                    .background(Color.gray.opacity(0.1))
                                    .cornerRadius(12)
                                    .padding(.horizontal)
                                Button("Speichern") {
                                    saveNickname()
                                }
                                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                                .foregroundColor(.white)
                                .padding(.horizontal, 32)
                                .padding(.vertical, 12)
                                .background(Color.blue)
                                .cornerRadius(8)
                                .padding()
                            } else {
                                // Profilbild anzeigen (auch wenn kein Nickname vorhanden ist)
                                profileImageView
                                
                                Text("Willkommen, \(nickname)!")
                                    .font(.title2)
                                    .bold()
                                if let locationsExist = locationsExist {
                                    if locationsExist {
                                        // Nur Begrüßung anzeigen, automatische Weiterleitung nach 2 Sekunden
                                    } else {
                                        Text("Du hast noch keine Standorte. Bitte lege im Profil einen neuen Standort an.")
                                            .multilineTextAlignment(.center)
                                            .foregroundColor(.gray)
                                            .padding()
                                        Button("Zum Profil") {
                                            selectedTab = 3 // Einstellungen-Tab
                                            showMain = true
                                        }
                                        .foregroundColor(.white)
                                        .font(.title3)
                                        .bold()
                                        .frame(width: 220)
                                        .padding()
                                        .background(Color.blue)
                                        .cornerRadius(32)
                                    }
                                } else {
                                    // Keine visuellen Lade-Vorgänge mehr - Daten werden im Hintergrund geladen
                                    // Leerer Bereich - keine Anzeige
                                }
                            }
                        }
                        .padding()
                        
                        Spacer()
                    }
                    .edgesIgnoringSafeArea(.top)
                }

                .alert(isPresented: $showError) {
                    Alert(title: Text("Fehler"), message: Text(errorMessage), dismissButton: .default(Text("OK")))
                }
            }
        }
        .task {
            guard !didPreload else { return }
            didPreload = true

            // Wichtig: Erst Nickname prüfen (steuert, was wir überhaupt laden)
            checkNickname()

            // Warmup NUR einmal starten (macht CloudKit-Setup, räumt Legacy-Cache)
            CloudKitManager.shared.initialWarmup()
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileImageUpdated)) { _ in
            // Aktualisiere das Profilbild, wenn es geändert wurde
            if let cachedImage = AppData.shared.cachedProfileImage {
                self.profileImage = cachedImage
                print("[DEBUG] StartView: Profilbild nach Update geladen")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToStartView)) { _ in
            // Profil wurde gelöscht - setze alles zurück für neuen Nickname
            print("[DEBUG] StartView: Empfange navigateToStartView - setze alles für neuen Nickname zurück")
            self.nickname = ""
            self.input = ""
            self.profileImage = nil
            self.showMain = false
            self.locationsExist = nil
            self.didPreload = false
        }
    }
    
    // MARK: - Helper Functions
    
    private func loadProfileImageForExistingUser() {
        // Falls nicht im Cache, lade aus CloudKit (nur für Updates)
        CloudKitManager.shared.fetchCurrentUserProfile { member in
            DispatchQueue.main.async {
                if let member = member, let avatar = member.avatar, !avatar.isEmpty {
                    CloudKitManager.shared.loadImageFromCloudKit(assetReference: avatar) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success(let image):
                                self.profileImage = image
                                // Speichere in UserDefaults für zukünftige schnelle Zugriffe
                                if let imageData = image.jpegData(compressionQuality: 0.8) {
                                    CloudKitManager.shared.saveProfileImageData(imageData)
                                }
                                print("[DEBUG] StartView: Profilbild aus CloudKit geladen (Update)")
                            case .failure(let error):
                                print("[ERROR] StartView: Fehler beim Laden des Profilbilds: \(error.localizedDescription)")
                                // Nur auf nil setzen, wenn noch kein Bild geladen ist
                                if self.profileImage == nil {
                                    self.profileImage = nil
                                }
                            }
                        }
                    }
                } else {
                    print("[DEBUG] StartView: Kein Profilbild in CloudKit gefunden")
                    // Nur auf nil setzen, wenn noch kein Bild geladen ist
                    if self.profileImage == nil {
                        self.profileImage = nil
                    }
                }
            }
        }
    }
    

    
    // MARK: - View Components
    
    private var profileImageView: some View {
        ZStack {
            if let profileImage = profileImage {
                Image(uiImage: profileImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 100, height: 100)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.blue, lineWidth: 3))
            } else {
                // Fallback: Erster Buchstabe des Nicknames oder "?"
                Circle()
                    .fill(Color.blue.opacity(0.1))
                    .frame(width: 100, height: 100)
                    .overlay(Circle().stroke(Color.blue, lineWidth: 3))
                
                Text(nickname.isEmpty ? "?" : String(nickname.prefix(1)).uppercased())
                    .font(.system(size: 40, weight: .bold))
                    .foregroundColor(.blue)
            }
        }
    }

    private func saveNickname() {
        // Kein isLoading = true mehr - Willkommens-Ansicht bleibt sichtbar
        let trimmed = self.input.trimmingCharacters(in: .whitespaces)
        
        // Erstelle oder aktualisiere das MemberProfile
        CKContainer.default().fetchUserRecordID { recordID, error in
            guard let recordID = recordID, error == nil else {
                DispatchQueue.main.async {
                    self.errorMessage = "Fehler beim Laden der User Record ID."
                    self.showError = true
                    // Kein isLoading = false mehr - Willkommens-Ansicht bleibt sichtbar
                }
                return
            }
            
            let newMember = MemberProfile(id: recordID.recordName, name: trimmed, userRecordID: recordID.recordName)
            
            CloudKitManager.shared.saveMemberProfile(newMember) { success in
                DispatchQueue.main.async {
                    if success {
                        self.nickname = trimmed
                        UserDefaults.standard.set(trimmed, forKey: "nickname")
                        UserDefaults.standard.set(recordID.recordName, forKey: "userRecordID")
                        
                        // Aktualisiere die vorladene Profildaten
                        AppData.shared.cachedMemberProfile = newMember
                        print("[DEBUG] StartView: Vorladene Profildaten aktualisiert: \(trimmed)")
                        
                        self.selectedTab = 0
                        self.showMain = true
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                    } else {
                        self.errorMessage = "Fehler beim Speichern des Nicknames. Bitte überprüfe deine Internetverbindung und versuche es erneut."
                        self.showError = true
                    }
                    // Kein isLoading = false mehr - Willkommens-Ansicht bleibt sichtbar
                }
            }
        }
    }

    private func checkNickname() {
        // Lade zuerst aus UserDefaults (schnell)
        let savedNickname = UserDefaults.standard.string(forKey: "nickname")
        if let savedNickname = savedNickname, !savedNickname.isEmpty {
            self.nickname = savedNickname
            self.input = savedNickname
            print("[DEBUG] StartView: Nickname aus UserDefaults geladen: \(savedNickname)")
            
            // Lade Profilbild SOFORT aus UserDefaults (schnellster Zugriff)
            if let imageData = CloudKitManager.shared.loadProfileImageData(),
               let image = UIImage(data: imageData) {
                self.profileImage = image
                print("[DEBUG] StartView: Profilbild sofort aus UserDefaults geladen")
            } else if let cachedImage = AppData.shared.cachedProfileImage {
                // Fallback auf Cache
                self.profileImage = cachedImage
                print("[DEBUG] StartView: Profilbild sofort aus Cache geladen")
            }
            
            // Lade Profilbild aus CloudKit im Hintergrund (für Updates)
            loadProfileImageForExistingUser()
            
            // Prüfe Standorte sofort (schnell)
            self.checkLocations()
        } else {
            // Nur wenn kein Nickname gespeichert ist, prüfe CloudKit im Hintergrund
            // Kein isLoading = true mehr - Willkommens-Ansicht bleibt sichtbar
            
            // Prüfe immer zuerst CloudKit als Quelle der Wahrheit
            CKContainer.default().accountStatus { status, error in
                DispatchQueue.main.async {
                    switch status {
                    case .available:
                        self.checkNicknameInCloudKit()
                    case .noAccount:
                        self.errorMessage = "Bitte melde dich in den Einstellungen bei iCloud an, um die App nutzen zu können."
                        self.showError = true
                    case .restricted:
                        self.errorMessage = "Der Zugriff auf iCloud ist eingeschränkt. Bitte überprüfe deine Einstellungen."
                        self.showError = true
                    case .couldNotDetermine:
                        self.errorMessage = "Der iCloud-Status konnte nicht ermittelt werden. Bitte überprüfe deine Internetverbindung."
                        self.showError = true
                    @unknown default:
                        self.errorMessage = "Ein unbekannter Fehler ist aufgetreten. Bitte versuche es später erneut."
                        self.showError = true
                    }
                }
            }
        }
    }
    
    private func checkNicknameInCloudKit() {
        CloudKitManager.shared.fetchCurrentUserProfile { member in
            DispatchQueue.main.async {
                if let member = member {
                    self.nickname = member.name
                    self.input = member.name
                    // Speichere den Nickname und die userRecordID in UserDefaults
                    UserDefaults.standard.set(member.name, forKey: "nickname")
                    UserDefaults.standard.set(member.userRecordID, forKey: "userRecordID")
                    
                    // Lade Profilbild, falls vorhanden (mit Cache-Optimierung)
                    if let avatar = member.avatar {
                        // Prüfe zuerst den Cache
                        // Prüfe zuerst UserDefaults (schnellster Zugriff)
                        if let imageData = CloudKitManager.shared.loadProfileImageData(),
                           let image = UIImage(data: imageData) {
                            self.profileImage = image
                            print("[DEBUG] StartView: Profilbild aus UserDefaults geladen")
                        } else if let cachedImage = AppData.shared.cachedProfileImage {
                            self.profileImage = cachedImage
                            print("[DEBUG] StartView: Profilbild aus Cache geladen")
                        } else {
                            // Lade aus CloudKit nur wenn nicht im Cache
                            CloudKitManager.shared.loadImageFromCloudKit(assetReference: avatar) { result in
                                DispatchQueue.main.async {
                                    switch result {
                                    case .success(let image):
                                        self.profileImage = image
                                        // Speichere in UserDefaults für zukünftige schnelle Zugriffe
                                        if let imageData = image.jpegData(compressionQuality: 0.8) {
                                            CloudKitManager.shared.saveProfileImageData(imageData)
                                        }
                                        print("[DEBUG] StartView: Profilbild erfolgreich geladen")
                                    case .failure(let error):
                                        print("[ERROR] StartView: Fehler beim Laden des Profilbilds: \(error.localizedDescription)")
                                        // Fallback: Verwende den ersten Buchstaben des Nicknames
                                        self.profileImage = nil
                                    }
                                }
                            }
                        }
                    }
                    
                    // Aktualisiere die vorladene Profildaten
                    AppData.shared.cachedMemberProfile = member
                    print("[DEBUG] StartView: Vorladene Profildaten geladen: \(member.name)")
                    
                    self.checkLocations()
                }
                // Kein isLoading = false mehr - Willkommens-Ansicht bleibt sichtbar
            }
        }
    }

    private func checkLocations() {
        let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""

        guard !nickname.isEmpty || !userRecordID.isEmpty else {
            // Noch kein Nutzer → keine teuren Loads
            self.locationsExist = nil
            return
        }

        // Prüfe zuerst beigetretene Standorte (schnell aus UserDefaults)
        let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
        let joinedCodes = userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
        
        // Wenn keine beigetretenen Standorte vorhanden sind, prüfe nur eigene Standorte
        if joinedCodes.isEmpty {
            CloudKitManager.shared.loadLocationsFromAllDatabases(useCache: false) { locations in
                DispatchQueue.main.async {
                    let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
                    let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                    
                    // Prüfe eigene Standorte (nach Nickname UND UserRecordID)
                    let ownLocations = locations.filter { location in
                        location.owner?.name == nickname || location.owner?.userRecordID == userRecordID
                    }
                    
                    // WICHTIG: Zeige alle Locations an, auch wenn sie noch keine Toilets haben!
                    // Das ist korrekt - Locations sind gültig, auch ohne Toilets
                    let saneLocations = ownLocations
                    self.locationsExist = !saneLocations.isEmpty
                    // Kein isLoading = false mehr - Willkommens-Ansicht bleibt sichtbar
                    
                    // Wenn Standorte existieren, nach 2 Sekunden zur MainView navigieren
                    if !ownLocations.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            self.selectedTab = 0
                            self.showMain = true
                        }
                    }
                }
            }
        } else {
            // Wenn beigetretene Standorte vorhanden sind, lade beide
            CloudKitManager.shared.loadLocationsFromAllDatabases(useCache: false) { locations in
                DispatchQueue.main.async {
                    let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
                    let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                    
                    // Prüfe eigene Standorte (nach Nickname UND UserRecordID)
                    let ownLocations = locations.filter { location in
                        location.owner?.name == nickname || location.owner?.userRecordID == userRecordID
                    }
                    
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                        DispatchQueue.main.async {
                            let filteredJoined = joinedLocations.filter { joined in
                                (joined.owner?.name != nickname && joined.owner?.userRecordID != userRecordID) && 
                                !ownLocations.contains(where: { myLoc in myLoc.id == joined.id })
                            }
                            
                            let allUserLocations = ownLocations + filteredJoined
                            // WICHTIG: Zeige alle Locations an, auch wenn sie noch keine Toilets haben!
                            // Das ist korrekt - Locations sind gültig, auch ohne Toilets
                            let saneLocations = allUserLocations
                            self.locationsExist = !saneLocations.isEmpty
                            // Kein isLoading = false mehr - Willkommens-Ansicht bleibt sichtbar
                            
                            // Wenn Standorte existieren, nach 2 Sekunden zur MainView navigieren
                            if !allUserLocations.isEmpty {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    self.selectedTab = 0
                                    self.showMain = true
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    private func preloadData() {
        print("[DEBUG] StartView: Starte Vorladen der Daten im Hintergrund")
        
        let group = DispatchGroup()
        
        // Lade Benutzerprofil
        group.enter()
        CloudKitManager.shared.fetchCurrentUserProfile { profile in
            if let profile = profile {
                AppData.shared.cachedMemberProfile = profile
                print("[DEBUG] StartView: Benutzerprofil vorladene: \(profile.name)")
            }
            group.leave()
        }
        
        // Lade alle Locations
        group.enter()
        CloudKitManager.shared.loadLocationsFromAllDatabases(useCache: false) { locations in
            AppData.shared.prefetchedLocations = locations
            print("[DEBUG] StartView: \(locations.count) Locations vorladene")
            
            // Lade auch alle User-Locations für das Profil
            let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
            let myLocations = locations.filter { $0.owner?.name == nickname }
            
            // Lade beigetretene Locations
            let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
            let joinedCodes = userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
            
            if !joinedCodes.isEmpty {
                group.enter()
                CloudKitManager.shared.fetchJoinedLocations(invitationCodes: joinedCodes) { joinedLocations in
                    let filteredJoined = joinedLocations.filter { joined in
                        joined.owner?.name != nickname && !myLocations.contains(where: { myLoc in myLoc.id == joined.id })
                    }
                    let allUserLocations = myLocations + filteredJoined
                    AppData.shared.prefetchedMembers = allUserLocations.flatMap { $0.members }
                    print("[DEBUG] StartView: \(allUserLocations.count) User-Locations vorladene")
                    group.leave()
                }
            } else {
                AppData.shared.prefetchedMembers = myLocations.flatMap { $0.members }
                print("[DEBUG] StartView: \(myLocations.count) eigene Locations vorladene")
            }
            group.leave()
        }
        
        // Markiere Daten als geladen, wenn alle Operationen abgeschlossen sind
        group.notify(queue: .main) {
            print("[DEBUG] StartView: Alle Daten vorladene")
            AppData.shared.isDataLoaded = true
        }
    }
}

#Preview {
    NavigationStack {
        StartView()
    }
} 
