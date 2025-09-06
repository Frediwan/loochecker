import SwiftUI
import CloudKit

struct LocationsSettingsView: View {
    @ObservedObject var mainViewModel: MainViewModel
    @State private var newLocationName = ""
    @State private var isSavingLocation = false
    @State private var showLocationSuccess = false
    @State private var isLoading = true
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var showDeleteAlert = false
    @State private var locationToDelete: LocationProfile? = nil
    @State private var showJoinLocationSheet = false
    @State private var editingLocation: LocationProfile? = nil
    @State private var selectedLocation: LocationProfile? = nil
    @State private var navigateToToiletsView: LocationProfile? = nil
    @State private var isUpdatingLocation = false
    @State private var showShareSheet = false
    @State private var shareLocation: LocationProfile? = nil

    @State private var isReloadingView = false
    @State private var isCreatingShare = false
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    
    var body: some View {
        mainContentView
        .background(
            LinearGradient(
                gradient: Gradient(colors: [
                    Color("bg-color"),  // bg-color oben
                    Color.white        // Weiß unten
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .alert("Fehler", isPresented: $showError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
        .alert("Privaten Standort löschen?", isPresented: $showDeleteAlert) {
            Button("Abbrechen", role: .cancel) {
                locationToDelete = nil
            }
            Button("Löschen", role: .destructive) {
                if let location = locationToDelete {
                    deleteLocation(location)
                }
            }
        } message: {
            Text("Beim Löschen werden auch alle mit diesem privaten Standort verknüpften Toiletten entfernt. Bist du sicher?")
        }
        .sheet(item: $selectedLocation) { location in
            LocationDetailSheet(location: location, mainViewModel: mainViewModel, onUpdate: { _ in })
        }
        .sheet(item: $navigateToToiletsView) { location in
            ToiletsView(location: location, mainViewModel: mainViewModel)
        }
        .sheet(isPresented: $showJoinLocationSheet) {
            JoinLocationView(mainViewModel: mainViewModel)
        }
        .sheet(isPresented: $showShareSheet) {
            if let location = shareLocation {
                ShareSheet(activityItems: [createShareText(for: location)])
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .sheet(item: $editingLocation) { location in
            LocationNameEditView(
                location: location,
                onSave: { newName in
                    saveLocationName(location: location, newName: newName)
                },
                onCancel: {
                    editingLocation = nil
                },
                existingNames: mainViewModel.allUserLocations.map { $0.name }
            )
        }
        .onAppear {
            // Verwende die Daten aus dem MainViewModel
            updateLocationsFromMainViewModel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadLocationsAndToilets)) { _ in
            // Nur loggen; tatsächliche Datenübernahme erfolgt über den Publisher des MainViewModel
            // Notification empfangen – die eigentliche Datenaktualisierung kommt über das ViewModel
        }
        .onReceive(mainViewModel.$allUserLocations) { _ in
            // Reagiere auf jede Zuweisung, unabhängig von Equatable
            // Publisher hat neue Werte geliefert – UI aktualisieren
            updateLocationsFromMainViewModel()
        }
        // iOS 17+: neues onChange API (keine Deprecation-Warnung)
        .onChange(of: mainViewModel.allUserLocations) { _, _ in
            // Änderungen im ViewModel – UI aktualisieren
            updateLocationsFromMainViewModel()
        }
        .navigationTitle("Private Standorte")
        .navigationBarTitleDisplayMode(.inline)
    }
    
    // MARK: - View Components
    
    private var addLocationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Neuen privaten Standort hinzufügen")
                .font(.headline)
                .foregroundColor(.primary)
            
            TextField("Name des privaten Standorts", text: $newLocationName)
                .padding(12)
                .background(Color(.systemGray6))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                )
            
            if mainViewModel.allUserLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased()) && !newLocationName.isEmpty {
                Text("Ein privater Standort mit diesem Namen existiert bereits.")
                    .font(.caption)
                    .foregroundColor(.red)
            }
            
            Button(action: {
                createNewLocation()
            }) {
                if isSavingLocation {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding()
                } else {
                    Text("Privaten Standort erstellen")
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(canCreateLocation ? Color.blue : Color.gray)
            )
            .disabled(!canCreateLocation || isSavingLocation)
            
            if showLocationSuccess {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text("Privater Standort erfolgreich erstellt!")
                        .foregroundColor(.green)
                }
                .font(.caption)
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private var myLocationsSection: some View {
        let myLocations = mainViewModel.allUserLocations.filter { location in
            location.isOwn
        }
        
        return VStack(alignment: .leading, spacing: 12) {
            Text("Meine privaten Standorte")
                .font(.headline)
                .foregroundColor(.primary)
            
            if isLoading {
                ProgressView("Lade private Standorte...")
                    .frame(maxWidth: .infinity)
                    .padding()
            } else if myLocations.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 32))
                        .foregroundColor(.gray)
                    
                    Text("Du hast noch keine privaten Standorte erstellt")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                ForEach(myLocations) { location in
                    locationCard(for: location, isOwned: true)
                        .id("\(location.id)_\(location.name)") // Force re-render when name changes
                }
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private var joinedLocationsSection: some View {
        let joinedLocations = mainViewModel.allUserLocations.filter { location in
            !location.isOwn
        }
        
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Beigetretene private Standorte")
                    .font(.headline)
                    .foregroundColor(.primary)
                
                Spacer()
                
                Button(action: {
                    showJoinLocationSheet = true
                }) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundColor(.blue)
                }
            }
            
            if joinedLocations.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "person.2")
                        .font(.system(size: 32))
                        .foregroundColor(.gray)
                    
                    Text("Du bist noch keinem privaten Standort beigetreten")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                ForEach(joinedLocations) { location in
                    locationCard(for: location, isOwned: false)
                        .id("\(location.id)_\(location.name)") // Force re-render when name changes
                }
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
        .padding(.horizontal)
    }
    
    private func locationCard(for location: LocationProfile, isOwned: Bool) -> some View {
        // Hole die aktuellsten Daten direkt aus dem MainViewModel
        let currentLocation = mainViewModel.allUserLocations.first { $0.id == location.id } ?? location
        
        return locationCardContent(for: currentLocation, isOwned: isOwned)
    }
    
    @ViewBuilder
    private func locationCardContent(for currentLocation: LocationProfile, isOwned: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        // NEU: Location-Typ Icon
                        Image(systemName: isOwned ? "house.fill" : "person.2.fill")
                            .foregroundColor(isOwned ? .green : .blue)
                            .font(.title3)
                        
                        Text(currentLocation.name)
                            .font(.title2)
                            .fontWeight(.bold)
                            .foregroundColor(.primary)
                    }
                    
                    HStack(spacing: 8) {
                        Text(isOwned ? "Besitzer" : "Gast")
                            .font(.caption)
                            .foregroundColor(.blue)
                        
                    }
                }
                
                Spacer()
                
                // Action Buttons
                HStack(spacing: 8) {
                    if isOwned {
                        Button(action: {
                            editingLocation = currentLocation
                        }) {
                            Image(systemName: "pencil")
                                .foregroundColor(.blue)
                        }
                        
                        Button(action: {
                            locationToDelete = currentLocation
                            showDeleteAlert = true
                        }) {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                    } else {
                        Button(action: {
                            leaveLocation(currentLocation)
                        }) {
                            Image(systemName: "person.fill.xmark")
                                .foregroundColor(.red)
                        }
                    }
                }
            }
            
            if isOwned {
                ownerActionsSection(for: currentLocation)
            }
        }
        .padding()
        .background(isOwned ? Color.blue.opacity(0.05) : Color.purple.opacity(0.05))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isOwned ? Color.blue.opacity(0.2) : Color.purple.opacity(0.2), lineWidth: 1)
        )
    }
    
    // MARK: - Main Content View
    @ViewBuilder
    private var mainContentView: some View {
        ZStack {
            contentScrollView
            
            // Loading overlay
            if isReloadingView {
                loadingOverlay
            }
        }
    }
    
    @ViewBuilder
    private var contentScrollView: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Neuen privaten Standort hinzufügen
                addLocationSection
                
                // Meine privaten Standorte
                myLocationsSection
                
                // Beigetretene private Standorte
                joinedLocationsSection
                
                // Test-Bereich entfernt für saubere UI
                
                Spacer(minLength: 40)
            }
            .padding(.top)
        }
        .id("locations_list") // Force re-render when locations change
        .opacity(isReloadingView ? 0.3 : 1.0) // Dim content during reload
        .disabled(isReloadingView) // Disable interaction during reload
    }
    
    @ViewBuilder
    private var loadingOverlay: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.5)
            Text("Lade Standorte...")
                .font(.headline)
                .foregroundColor(.primary)
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 5)
        )
    }
    
    // MARK: - Computed Properties
    
    private var debugSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Debug-Tools")
                .font(.headline)
                .foregroundColor(.secondary)
            
            Button(action: {
                CloudKitManager.shared.clearAllDebugLogs { success in
                    DispatchQueue.main.async {
                        if success {
                            print("[DEBUG] Debug-Logs erfolgreich gelöscht")
                        } else {
                            print("[ERROR] Fehler beim Löschen der Debug-Logs")
                        }
                    }
                }
            }) {
                Label("Alle Debug-Logs löschen", systemImage: "trash")
                    .foregroundColor(.red)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding()
        .background(Color.red.opacity(0.1))
        .cornerRadius(12)
    }
    
    private var canCreateLocation: Bool {
        !newLocationName.isEmpty && 
        !mainViewModel.allUserLocations.map({ $0.name.lowercased() }).contains(newLocationName.lowercased())
    }
    
    // MARK: - Helper Methods
    
    private func reloadViewWithLoading() {
        // Sichtbarer Ladezustand, UI bleibt aber an MainViewModel gebunden
        isLoading = true
        isReloadingView = true
        isUpdatingLocation = false
        isSavingLocation = false
        showLocationSuccess = false
        newLocationName = ""
        
        // Warte auf neues MainViewModel-Update (kommt via Notification/Fetch)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.isReloadingView = false
            self.isLoading = false
        }
    }
    
    private func updateLocationsFromMainViewModel() {
        // Aktualisiert Lade-Status basierend auf ViewModel-Änderungen
        // Daten stammen direkt aus mainViewModel; hier nur Ladeflag sauber setzen
        isLoading = false
    }
    
    // loadLocations() entfernt – View ist reaktiv an mainViewModel gebunden
    
    /// Erstellt einen neuen privaten Standort für den aktuellen Benutzer und fügt ihn
    /// sofort optimistisch zur Liste (`mainViewModel.allUserLocations`) hinzu.
    private func createNewLocation() {
        guard canCreateLocation else { return }
        
        isSavingLocation = true
        let invitationCode = randomInvitationCode()
        let nickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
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
            members: [ownerMember],
            toilets: [],
            recordID: nil,
            invitationCode: invitationCode
        )
        
        CloudKitManager.shared.saveLocation(location) { success in
            DispatchQueue.main.async {
                self.isSavingLocation = false
                if success {
                    // Textfeld sofort leeren, um Validierungsfehler zu vermeiden
                    self.newLocationName = ""
                    
                    // Sofort in die Datenquelle (ViewModel) einfügen – Neuzuweisung triggert UI
                    self.mainViewModel.allUserLocations = [location] + self.mainViewModel.allUserLocations
                    self.showLocationSuccess = true
                    self.isLoading = false

                    // Andere Views benachrichtigen (CloudKit Sync folgt asynchron)
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    self.errorMessage = "Fehler beim Erstellen des privaten Standorts."
                    self.showError = true
                }
            }
        }
    }
    
    /// Speichert einen neuen Namen für einen bestehenden Standort (optimistisches Update).
    private func saveLocationName(location: LocationProfile, newName: String) {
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
        let existingLocation = mainViewModel.allUserLocations.first { 
            $0.name.lowercased() == trimmedName.lowercased() && $0.id != location.id 
        }
        if existingLocation != nil {
            errorMessage = "Ein Standort mit diesem Namen existiert bereits."
            showError = true
            return
        }
        
        // Zeige Ladezustand
        isUpdatingLocation = true
        
        // CloudKit-Speicherung
        var updated = location
        updated.name = trimmedName

        // Optimistisches UI-Update: sofort lokalen Zustand aktualisieren und Sheet schließen
        // Globales Array im ViewModel neu zuweisen (Quelle der Wahrheit für die Liste)
        self.mainViewModel.allUserLocations = self.mainViewModel.allUserLocations.map { loc in
            loc.id == location.id ? {
                var copy = loc
                copy.name = trimmedName
                return copy
            }() : loc
        }
        self.editingLocation = nil
        
        CloudKitManager.shared.saveLocation(updated) { success in
            DispatchQueue.main.async {
                self.isUpdatingLocation = false
                
                if success {
                    // Benachrichtige alle Views, dass sie sich aktualisieren sollen
                    print("[DEBUG] LocationsSettingsView: Sende Notification")
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    // Rollback: Lade erneut, falls Server-Update fehlschlug
                    self.errorMessage = "Fehler beim Aktualisieren des privaten Standortnamens."
                    self.showError = true
                    self.reloadViewWithLoading()
                }
            }
        }
    }
    
    /// Löscht einen eigenen Standort (optimistisches Entfernen, Rollback bei Fehler).
    private func deleteLocation(_ location: LocationProfile) {
        // Optimistisch: sofort aus der Liste entfernen
        let previous = self.mainViewModel.allUserLocations
        self.mainViewModel.allUserLocations = previous.filter { $0.id != location.id }
        self.locationToDelete = nil

        CloudKitManager.shared.deleteLocationAndToilets(location: location) { success in
            DispatchQueue.main.async {
                if success {
                    // Benachrichtige andere Views
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    // Rollback und Fehler anzeigen
                    self.mainViewModel.allUserLocations = previous
                    self.errorMessage = "Fehler beim Löschen des privaten Standorts."
                    self.showError = true
                }
            }
        }
    }
    
    /// Verlässt einen beigetretenen Standort (optimistisches Entfernen, Rollback bei Fehler).
    private func leaveLocation(_ location: LocationProfile) {
        // Optimistisch: sofort aus der Liste entfernen
        let previous = self.mainViewModel.allUserLocations
        self.mainViewModel.allUserLocations = previous.filter { $0.id != location.id }

        CloudKitManager.shared.removeMemberFromLocation(location: location) { success in
            DispatchQueue.main.async {
                if success {
                    if var codes = self.userDefaults?.stringArray(forKey: "joinedInvitationCodes") {
                        codes.removeAll { $0 == location.invitationCode }
                        self.userDefaults?.set(codes, forKey: "joinedInvitationCodes")
                        self.userDefaults?.synchronize()
                    }
                    // Benachrichtige andere Views
                    NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                } else {
                    // Rollback und Fehler anzeigen
                    self.mainViewModel.allUserLocations = previous
                    self.errorMessage = "Fehler beim Verlassen des privaten Standorts"
                    self.showError = true
                }
            }
        }
    }
    
    private func createShareText(for location: LocationProfile) -> String {
        return """
        Hey! 👋

        Ich habe einen neuen Standort in ToiletCheck erstellt und würde mich freuen, wenn du beitrittst!

        🏠 Standort: \(location.name)
        🔑 Einladungscode: \(location.invitationCode)

        📱 Lade dir ToiletCheck aus dem App Store herunter und gib den Code ein, um beizutreten!
        🔗 https://apps.apple.com/app/id6747179368

        Viel Spaß! 😊
        #ToiletCheck #App #Einladung
        """
    }
    
    private func createWhatsAppOptimizedText(for location: LocationProfile) -> String {
        return """
        Hey! 👋

        Ich habe einen neuen Standort in ToiletCheck erstellt und würde mich freuen, wenn du beitrittst!

        🏠 Standort: \(location.name)
        🔑 Einladungscode: \(location.invitationCode)

        📱 Lade dir ToiletCheck aus dem App Store herunter und gib den Code ein, um beizutreten!

        Viel Spaß! 😊
        """
    }
    
    private func createWhatsAppOnlyText(for location: LocationProfile) -> String {
        return """
        Hey! 👋

        Ich habe einen neuen Standort in ToiletCheck erstellt und würde mich freuen, wenn du beitrittst!

        🏠 Standort: \(location.name)
        🔑 Einladungscode: \(location.invitationCode)

        📱 Lade dir ToiletCheck aus dem App Store herunter und gib den Code ein, um beizutreten!

        Viel Spaß! 😊
        """
    }
    
    private func presentShareSheet(for location: LocationProfile) {
        // Erstelle nur den WhatsApp-optimierten Text ohne URL
        let whatsAppText = createWhatsAppOnlyText(for: location)
        
        // Erstelle Share-Items - nur Text, keine URL
        let shareItems: [Any] = [whatsAppText]
        
        let activityVC = UIActivityViewController(activityItems: shareItems, applicationActivities: nil)
        
        // Exclude bestimmte Activity Types, die nicht funktionieren
        activityVC.excludedActivityTypes = [
            .assignToContact,
            .addToReadingList,
            .openInIBooks,
            .markupAsPDF
        ]
        
        // Für iPad: Setze die Quelle für das Popover
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            activityVC.popoverPresentationController?.sourceView = window
            activityVC.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
        }
        
        // Präsentiere das Share-Sheet
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first,
           let rootViewController = window.rootViewController {
            rootViewController.present(activityVC, animated: true)
        }
    }
    
    private func presentShareSheetWithLink(for location: LocationProfile) {
        // Erstelle Share-Items mit Text und Link für andere Apps
        let shareItems: [Any] = [
            createShareText(for: location),
            URL(string: "https://apps.apple.com/app/id6747179368")!
        ]
        
        let activityVC = UIActivityViewController(activityItems: shareItems, applicationActivities: nil)
        
        // Exclude bestimmte Activity Types, die nicht funktionieren
        activityVC.excludedActivityTypes = [
            .assignToContact,
            .addToReadingList,
            .openInIBooks,
            .markupAsPDF
        ]
        
        // Für iPad: Setze die Quelle für das Popover
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            activityVC.popoverPresentationController?.sourceView = window
            activityVC.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
        }
        
        // Präsentiere das Share-Sheet
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first,
           let rootViewController = window.rootViewController {
            rootViewController.present(activityVC, animated: true)
        }
    }
    
    private func presentShareFlow(for location: LocationProfile) {
        CloudKitManager.shared.createShare(for: location) { share, record, error in
            if let share = share, let _ = record {
                DispatchQueue.main.async {
                    let controller = UICloudSharingController(share: share, container: CKContainer.default())
                    controller.availablePermissions = [.allowPrivate, .allowReadOnly]
                    controller.delegate = nil
                    if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                       let root = windowScene.windows.first?.rootViewController {
                        root.present(controller, animated: true)
                    }
                }
            } else if let error = error {
                print("[ERROR] Teilen fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }
    
    // MARK: - Owner Actions Section
    @ViewBuilder
    private func ownerActionsSection(for location: LocationProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Einladungscode direkt anzeigen (sofort verfügbar)
            VStack(alignment: .leading, spacing: 8) {
                Text("Einladungscode")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                HStack(spacing: 16) {
                    Text(location.invitationCode)
                        .font(.caption.monospaced())
                        .foregroundColor(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.systemGray6))
                        .cornerRadius(6)
                    
                    Button(action: {
                        UIPasteboard.general.string = location.invitationCode
                    }) {
                        Image(systemName: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    
                    Button(action: { presentShareSheet(for: location) }) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    
                    Button(action: { navigateToToiletsView = location }) {
                        Text("Toiletten verwalten")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color.blue)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }
    
    // Test-Bereich entfernt für saubere UI
    
    // Alle Test-Funktionen entfernt für saubere UI
}

// MARK: - Share Sheet
struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        return controller
    }
    
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#Preview {
    LocationsSettingsView(mainViewModel: MainViewModel())
}
