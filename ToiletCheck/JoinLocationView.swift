import SwiftUI

struct JoinLocationView: View {
    // Optional: Wenn vorhanden, wird das MainViewModel reaktiv aktualisiert
    var mainViewModel: MainViewModel? = nil
    @Environment(\.presentationMode) var presentationMode
    @State private var code = ""
    @State private var isLoading = false
    @State private var showError = false
    @State private var errorMessage = ""
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Header
            HStack {
                Spacer()
                Text("Standort beitreten")
                    .font(.title2)
                    .bold()
                Spacer()
            }
            .padding(.top, 24)
            .padding(.horizontal)
            
            VStack(spacing: 24) {
                TextField("Standortcode", text: $code)
                    .padding()
                    .background(Color(.systemGray6))
                    .cornerRadius(20)
                    .padding(.horizontal)
                    .autocapitalization(.allCharacters)

                if isLoading {
                    ProgressView()
                } else {
                    Button(action: joinAction) {
                        Text("Beitreten")
                            .foregroundColor(.white)
                            .font(.title3)
                            .bold()
                            .frame(width: 160)
                            .padding()
                            .background(Color.blue)
                            .cornerRadius(32)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.bottom, 32)
        }
        .presentationDetents([.height(300)])
        .alert(isPresented: $showError) {
            Alert(title: Text("Fehler"), message: Text(errorMessage), dismissButton: .default(Text("OK")))
        }
    }

    private func joinAction() {
        isLoading = true
        let enteredCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // EMPFOHLENE SAUBERE ARCHITEKTUR: Code → Public Invite → shareURL → CKFetchShareMetadata → CKAcceptShares
        CloudKitManager.shared.joinLocation(usingInviteCode: enteredCode) { result in
            isLoading = false
            switch result {
            case .success:
                // InvitationCode speichern
                var codes = self.userDefaults?.stringArray(forKey: "joinedInvitationCodes") ?? []
                if !codes.contains(enteredCode) {
                    codes.append(enteredCode)
                    self.userDefaults?.set(codes, forKey: "joinedInvitationCodes")
                    self.userDefaults?.synchronize()
                }
                
                // Reaktive Aktualisierung: Lade den beigetretenen Standort und cache ihn
                CloudKitManager.shared.fetchJoinedLocations(invitationCodes: [enteredCode]) { joined in
                    DispatchQueue.main.async {
                        // Cache die beigetretene Location
                        if let joinedLocation = joined.first {
                            self.cacheJoinedLocation(joinedLocation)
                        }
                        
                        // Aktualisiere das MainViewModel sofort
                        if let vm = self.mainViewModel {
                            let existing = Set(vm.allUserLocations.map { $0.id })
                            let toAdd = joined.filter { !existing.contains($0.id) }
                            if !toAdd.isEmpty {
                                vm.allUserLocations = vm.allUserLocations + toAdd
                                print("[DEBUG] JoinLocationView: \(toAdd.count) neue Locations zum MainViewModel hinzugefügt")
                            }
                        }
                        
                        // WICHTIG: Lade alle Daten neu, um die UI zu aktualisieren
                        if let vm = self.mainViewModel {
                            vm.loadAllUserLocations()
                            vm.loadData()
                        }
                        
                        // Zusätzliche Notification für andere Views
                        NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                        
                        // Kurze Verzögerung, damit die UI aktualisiert werden kann
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            presentationMode.wrappedValue.dismiss()
                        }
                    }
                }
                
            case .failure(let error):
                print("[ERROR] Join fehlgeschlagen: \(error.localizedDescription)")
                // Prüfe, ob der Code existiert
                CloudKitManager.shared.inviteExists(for: enteredCode) { exists in
                    DispatchQueue.main.async {
                        if exists {
                            errorMessage = "Beitritt fehlgeschlagen: \(error.localizedDescription)"
                        } else {
                            errorMessage = "Bitte beim Besitzer 'Einladungscode erstellen' tippen. Der eingegebene Code existiert nicht."
                        }
                        showError = true
                    }
                }
            }
        }
    }
    
    private func cacheJoinedLocation(_ location: LocationProfile) {
        do {
            // Lade bestehende gecachte Locations
            var cachedLocations: [LocationProfile] = []
            if let cachedData = UserDefaults.standard.data(forKey: "cachedJoinedLocations"),
               let decoded = try? JSONDecoder().decode([LocationProfile].self, from: cachedData) {
                cachedLocations = decoded
            }
            
            // Füge die neue Location hinzu (falls nicht bereits vorhanden)
            if !cachedLocations.contains(where: { $0.id == location.id }) {
                cachedLocations.append(location)
                
                // Speichere den aktualisierten Cache
                let encodedData = try JSONEncoder().encode(cachedLocations)
                UserDefaults.standard.set(encodedData, forKey: "cachedJoinedLocations")
                print("[DEBUG] JoinLocationView: Beigetretene Location gecacht: \(location.name)")
            }
        } catch {
            print("[ERROR] JoinLocationView: Fehler beim Cachen der Location: \(error)")
        }
    }
}

#Preview {
    JoinLocationView(mainViewModel: MainViewModel())
}