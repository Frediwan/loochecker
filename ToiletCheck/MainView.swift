import SwiftUI
import CloudKit
import MapKit

// MARK: - Datenmodelle
// ENTFERNT: enum Gender
// ENTFERNT: enum PaperStatus
// ENTFERNT: enum SoapStatus
// ENTFERNT: struct Toilet

struct Location: Identifiable {
    let id = UUID()
    let name: String
    var toilets: [Toilet]
}

// MARK: - MainView
struct MainView: View {
    @State private var selectedFilters: Set<String> = []
    @State private var shouldNavigateToStartView = false
    @State private var selectedTab = 0 // 0: Privat, 1: Öffentlich, 2: Einstellungen
    @Namespace private var toiletNamespace
    
    @StateObject private var viewModel = MainViewModel()
    @AppStorage("nickname") private var nickname: String = ""
    @State private var shouldShowStartView = false

    private var filteredToilets: [Toilet] {
        if selectedFilters.isEmpty {
            return viewModel.toilets
        } else {
            let filteredLocationIDs = viewModel.locations.filter { selectedFilters.contains($0.name) }.map { $0.id }
            return viewModel.toilets.filter { toilet in
                if let location = viewModel.locations.first(where: { $0.toilets.contains(where: { $0.id == toilet.id }) }) {
                    return filteredLocationIDs.contains(location.id)
                }
                return false
            }
        }
    }
    
    private var availableToilets: [Toilet] {
        filteredToilets.filter { $0.isAvailable }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    
    private var occupiedToilets: [Toilet] {
        filteredToilets.filter { !$0.isAvailable }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading && !AppData.shared.isDataLoaded && AppData.shared.prefetchedLocations == nil {
                ProgressView("Lade Daten ...")
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedTab == 1 {
                PublicToiletsView()
            } else if selectedTab == 2 {
                SettingsMainView(mainViewModel: viewModel)
            } else {
                mainContentView
            }
            
            // Tab-Navigation nur anzeigen, wenn nicht geladen wird oder Daten bereits geladen sind
            if !viewModel.isLoading || AppData.shared.isDataLoaded {
                Divider()
                tabBar
            }
        }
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
        .onAppear {
            // Lade immer die Daten, auch wenn vorladene Daten vorhanden sind
            print("[DEBUG] MainView: onAppear - Lade Daten")
            viewModel.loadData()
        }
        .refreshable {
            // Pull-to-Refresh: Cache invalidieren und frische Daten laden
            print("[DEBUG] MainView: Pull-to-Refresh - Lade frische Daten")
            viewModel.loadData(useCache: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadLocationsAndToilets)) { _ in
            viewModel.loadData()
        }
        .fullScreenCover(isPresented: $shouldNavigateToStartView) {
            NavigationStack {
                StartView()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToStartView)) { _ in
            print("[DEBUG] 🏠 MainView: Empfange navigateToStartView Notification - navigiere zur StartView")
            print("[DEBUG] 🏠 MainView: Aktueller selectedTab: \(selectedTab)")
            print("[DEBUG] 🏠 MainView: shouldNavigateToStartView vor Änderung: \(shouldNavigateToStartView)")
            selectedTab = 0  // Wechsle zurück zum Haupt-Tab
            shouldNavigateToStartView = true
            print("[DEBUG] 🏠 MainView: Nach Änderung - selectedTab: \(selectedTab), shouldNavigateToStartView: \(shouldNavigateToStartView)")
        }
        .onReceive(NotificationCenter.default.publisher(for: .resetAppStorageNickname)) { _ in
            print("[DEBUG] 🏠 MainView: Empfange resetAppStorageNickname Notification")
            print("[DEBUG] 🏠 MainView: Nickname vor Reset: '\(nickname)'")
            nickname = ""
            print("[DEBUG] 🏠 MainView: Nickname nach Reset: '\(nickname)'")
        }
    }
    
    @ViewBuilder
    private var mainContentView: some View {
        if viewModel.locations.isEmpty {
            emptyStateView
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Image("loocheckerheadline")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 75)
                        Spacer()
                    }
                    .padding(.top, 20)
                    
                    ChipScrollView(locations: viewModel.locations, nickname: nickname, selectedFilters: $selectedFilters)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                    
                    // WICHTIG: Zeige Toilets oder Nachricht basierend auf ausgewählten Locations
                    if selectedFilters.isEmpty {
                        // Keine Filter ausgewählt - zeige alle verfügbaren Toilets
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Verfügbar")
                                .font(.title2)
                                .bold()
                                .padding(.horizontal, 15)
                            
                            if availableToilets.isEmpty {
                                Text("Keine verfügbaren Toiletten")
                                    .font(.body)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 15)
                            } else {
                                ForEach(availableToilets) { toilet in
                                    ToiletRowWrapper(
                                        toilet: toilet,
                                        namespace: toiletNamespace,
                                        locations: viewModel.locations,
                                        onUpdate: { updatedToilet in
                                            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) {
                                                viewModel.updateToilet(updatedToilet)
                                            }
                                        }
                                    )
                                    .matchedGeometryEffect(id: toilet.id, in: toiletNamespace)
                                    .transition(.asymmetric(
                                        insertion: .scale.combined(with: .opacity),
                                        removal: .scale.combined(with: .opacity)
                                    ))
                                    .padding(.horizontal, 15)
                                }
                            }
                            
                            Text("Besetzt")
                                .font(.title2)
                                .bold()
                                .padding(.horizontal, 15)
                                .padding(.top)
                            
                            if occupiedToilets.isEmpty {
                                Text("Keine besetzten Toiletten")
                                    .font(.body)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 15)
                            } else {
                                ForEach(occupiedToilets) { toilet in
                                    ToiletRowWrapper(
                                        toilet: toilet,
                                        namespace: toiletNamespace,
                                        locations: viewModel.locations,
                                        onUpdate: { updatedToilet in
                                            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) {
                                                viewModel.updateToilet(updatedToilet)
                                            }
                                        }
                                    )
                                    .matchedGeometryEffect(id: toilet.id, in: toiletNamespace)
                                    .transition(.asymmetric(
                                        insertion: .scale.combined(with: .opacity),
                                        removal: .scale.combined(with: .opacity)
                                    ))
                                    .padding(.horizontal, 15)
                                }
                            }
                        }
                    } else {
                        // Filter ausgewählt - prüfe ob die ausgewählten Locations Toilets haben
                        let selectedLocations = viewModel.locations.filter { selectedFilters.contains($0.name) }
                        let _ = selectedLocations.contains { !$0.toilets.isEmpty }
                        
                        // Zeige immer die Überschriften, auch ohne Toiletten
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Verfügbar")
                                .font(.title2)
                                .bold()
                                .padding(.horizontal, 15)
                            
                            if availableToilets.isEmpty {
                                Text("Keine verfügbaren Toiletten")
                                    .font(.body)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 15)
                            } else {
                                ForEach(availableToilets) { toilet in
                                    ToiletRowWrapper(
                                        toilet: toilet,
                                        namespace: toiletNamespace,
                                        locations: viewModel.locations,
                                        onUpdate: { updatedToilet in
                                            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) {
                                                viewModel.updateToilet(updatedToilet)
                                            }
                                        }
                                    )
                                    .matchedGeometryEffect(id: toilet.id, in: toiletNamespace)
                                    .transition(.asymmetric(
                                        insertion: .scale.combined(with: .opacity),
                                        removal: .scale.combined(with: .opacity)
                                    ))
                                    .padding(.horizontal, 15)
                                }
                            }
                                
                            Text("Besetzt")
                                .font(.title2)
                                .bold()
                                .padding(.horizontal, 15)
                                .padding(.top)
                                
                            if occupiedToilets.isEmpty {
                                Text("Keine besetzten Toiletten")
                                    .font(.body)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 15)
                            } else {
                                ForEach(occupiedToilets) { toilet in
                                    ToiletRowWrapper(
                                        toilet: toilet,
                                        namespace: toiletNamespace,
                                        locations: viewModel.locations,
                                        onUpdate: { updatedToilet in
                                            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) {
                                                viewModel.updateToilet(updatedToilet)
                                            }
                                        }
                                    )
                                    .matchedGeometryEffect(id: toilet.id, in: toiletNamespace)
                                    .transition(.asymmetric(
                                        insertion: .scale.combined(with: .opacity),
                                        removal: .scale.combined(with: .opacity)
                                    ))
                                    .padding(.horizontal, 15)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 80)
                .animation(.spring(response: 0.6, dampingFraction: 0.8), value: viewModel.toilets)
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "toilet")
                .resizable()
                .scaledToFit()
                .frame(width: 60, height: 60)
                .foregroundColor(.gray.opacity(0.5))
            
            VStack(spacing: 8) {
                Text("Noch keine Standorte")
                    .font(.title2)
                    .bold()
                    .foregroundColor(.gray)
                Text("Erstelle deinen ersten")
                    .font(.title2)
                    .bold()
                    .foregroundColor(.gray)
                Text("privaten Standort!")
                    .font(.title2)
                    .bold()
                    .foregroundColor(.gray)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tabBar: some View {
        HStack {
            tabBarButton(title: "Privat", icon: "house", tab: 0)
            tabBarButton(title: "Öffentlich", icon: "map", tab: 1)
            tabBarButton(title: "Einstellungen", icon: "gearshape", tab: 2)
        }
        .padding(.vertical, 12)
    }
    
    private func tabBarButton(title: String, icon: String, tab: Int) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .foregroundColor(selectedTab == tab ? .blue : .gray)
            Text(title)
                .font(.caption)
                .foregroundColor(selectedTab == tab ? .blue : .gray)
        }
        .frame(maxWidth: .infinity)
        .onTapGesture { selectedTab = tab }
    }
}

// MARK: - ChipScrollView
struct ChipScrollView: View {
    let locations: [LocationProfile]
    let nickname: String
    @Binding var selectedFilters: Set<String>
    
    @State private var showNoToiletsAlert = false
    @State private var selectedLocationName = ""
    
    var body: some View {
        Group {
            if !filteredLocations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(filteredLocations, id: \.name) { location in
                            Button(action: {
                                if location.toilets.isEmpty {
                                    selectedLocationName = location.name
                                    showNoToiletsAlert = true
                                } else {
                                    if selectedFilters.contains(location.name) {
                                        selectedFilters.remove(location.name)
                                    } else {
                                        selectedFilters.insert(location.name)
                                    }
                                }
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: location.isOwn ? "house.fill" : "person.2.fill")
                                        .foregroundColor(selectedFilters.contains(location.name) ? .white : (location.toilets.isEmpty ? .gray : .blue))
                                        .font(.caption)
                                    
                                    Text(location.name)
                                        .font(.caption)
                                        .fontWeight(.medium)
                                        .foregroundColor(selectedFilters.contains(location.name) ? .white : .primary)
                                    
                                    Text("(\(location.toilets.count))")
                                        .font(.caption2)
                                        .foregroundColor(selectedFilters.contains(location.name) ? .white.opacity(0.8) : .secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    selectedFilters.contains(location.name) ? Color.blue :
                                    (location.toilets.isEmpty ? Color.gray.opacity(0.2) : Color.gray.opacity(0.1))
                                )
                                .cornerRadius(20)
                            }
                            .disabled(location.toilets.isEmpty)
                        }
                    }
                    .padding(.horizontal, 15)
                }
            }
        }
        .alert("Keine Toiletten", isPresented: $showNoToiletsAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Für den Standort '\(selectedLocationName)' sind noch keine Toiletten hinterlegt.")
        }
    }
    
    private var filteredLocations: [LocationProfile] {
        print("[DEBUG] ChipScrollView: Alle Locations: \(locations.map { "\($0.name) (isOwn: \($0.isOwn), toilets: \($0.toilets.count))" })")
        
        let filtered = locations.filter { location in
            let hasValidName = !location.name.isEmpty
            let hasToilets = !location.toilets.isEmpty
            let _ = isOwnedLocation(location, nickname: nickname)
            
            print("[DEBUG] ChipScrollView: Location '\(location.name)': isOwn=\(location.isOwn), toilets=\(location.toilets.count), hasToilets=\(hasToilets)")
            
            // Zeige alle Locations mit gültigen Namen (auch ohne Toiletten)
            return hasValidName
        }
        
        print("[DEBUG] ChipScrollView: Gefilterte Locations: \(filtered.map { "\($0.name) (isOwn: \($0.isOwn), toilets: \($0.toilets.count))" })")
        return filtered
    }
    
    private func isOwnedLocation(_ location: LocationProfile, nickname: String) -> Bool {
        let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
        return location.owner?.name == nickname || location.owner?.userRecordID == userRecordID
    }
}

// MARK: - ToiletRowWrapper
struct ToiletRowWrapper: View {
    let toilet: Toilet
    let namespace: Namespace.ID
    let locations: [LocationProfile]
    let onUpdate: (Toilet) -> Void
    
    @State private var isBouncing = false
    @State private var didAppear = false
    
    var body: some View {
        HStack(spacing: 15) {
            // Toilet Info
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(toilet.name)
                        .font(.headline)
                        .foregroundColor(toilet.isAvailable ? .primary : .secondary)
                    
                    // Gender Icon
                    Image(genderAssetName(for: toilet.gender))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .foregroundColor(toilet.isAvailable ? .primary : .secondary)
                    
                    Spacer()
                }
                
                // Status indicators
                HStack(spacing: 12) {
                    Button(action: {
                        if isOwnedLocation {
                            var updatedToilet = toilet
                            updatedToilet.paperINT = (updatedToilet.paperINT + 1) % PaperStatus.allCases.count
                            onUpdate(updatedToilet)
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(toilet.paper == .available ? "paper-green" : "paper-red")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                            Text("Papier")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(!isOwnedLocation)
                    
                    Button(action: {
                        if isOwnedLocation {
                            var updatedToilet = toilet
                            updatedToilet.soapINT = (updatedToilet.soapINT + 1) % SoapStatus.allCases.count
                            onUpdate(updatedToilet)
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(toilet.soap == .available ? "soap-green" : "soap-red")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                            Text("Seife")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(!isOwnedLocation)
                }
            }
            
            // Status Toggle (nur für eigene Locations)
            if isOwnedLocation {
                Button(action: {
                    var updatedToilet = toilet
                    updatedToilet.isAvailable.toggle()
                    onUpdate(updatedToilet)
                }) {
                    Image(systemName: toilet.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(toilet.isAvailable ? .green : .red)
                        .font(.title2)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding()
        .background(Color.white)
        .cornerRadius(12)
        .shadow(radius: 2)
        .scaleEffect(isBouncing ? 1.05 : 1.0)
        .onAppear {
            if !didAppear {
                didAppear = true
                withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) {
                    isBouncing = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) {
                        isBouncing = false
                    }
                }
            }
        }
    }
    
    private var toiletLocation: LocationProfile? {
        return locations.first { location in
            location.toilets.contains { $0.id == toilet.id }
        }
    }
    
    private var isOwnedLocation: Bool {
        toiletLocation?.isOwn ?? false
    }
    
    func genderAssetName(for gender: Gender) -> String {
        switch gender {
        case .male: return "mann"
        case .female: return "frau"
        case .unisex: return "unisex"
        }
    }
    
    func iconSize(for gender: Gender) -> CGFloat {
        switch gender {
        case .male, .female: return 22
        case .unisex: return 20
        }
    }
}

extension Array where Element: Identifiable {
    func indexOf(id: Element.ID) -> Int? {
        self.firstIndex { $0.id == id }
    }
}

// MARK: - ExampleDataView
struct ExampleDataView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Beispiel-Daten")
                .font(.title2)
                .bold()
            
            Text("Dies sind Beispiel-Daten für die Entwicklung.")
                .font(.body)
                .multilineTextAlignment(.center)
            
            Text("In der finalen App werden hier echte Daten aus CloudKit angezeigt.")
                .font(.caption)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
        .foregroundColor(.gray)
        .padding()
        .onAppear {
            print("[DEBUG] ExampleDataView wird angezeigt!")
        }
    }
}
