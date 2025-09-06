import SwiftUI
import MapKit
import CoreLocation

// MARK: - OSM API Response Models
struct OSMResponse: Codable {
    let elements: [OSMElement]
}

struct OSMElement: Codable {
    let type: String
    let id: Int
    let lat: Double?
    let lon: Double?
    let tags: [String: String]?
}

struct OSMNode: Codable {
    let type: String
    let id: Int
    let lat: Double?
    let lon: Double?
    let tags: [String: String]?
}

struct PublicToilet: Identifiable, Codable {
    let id = UUID()
    let name: String
    let address: String
    let coordinate: CLLocationCoordinate2D
    let distance: Double?
    let isWheelchairAccessible: Bool
    let isFree: Bool
    let openingHours: String?
    let phoneNumber: String?
    
    enum CodingKeys: String, CodingKey {
        case name, address, latitude, longitude, distance, isWheelchairAccessible, isFree, openingHours, phoneNumber
    }
    
    init(name: String, address: String, coordinate: CLLocationCoordinate2D, distance: Double? = nil, isWheelchairAccessible: Bool = false, isFree: Bool = true, openingHours: String? = nil, phoneNumber: String? = nil) {
        self.name = name
        self.address = address
        self.coordinate = coordinate
        self.distance = distance
        self.isWheelchairAccessible = isWheelchairAccessible
        self.isFree = isFree
        self.openingHours = openingHours
        self.phoneNumber = phoneNumber
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        address = try container.decode(String.self, forKey: .address)
        let latitude = try container.decode(Double.self, forKey: .latitude)
        let longitude = try container.decode(Double.self, forKey: .longitude)
        coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        distance = try container.decodeIfPresent(Double.self, forKey: .distance)
        isWheelchairAccessible = try container.decodeIfPresent(Bool.self, forKey: .isWheelchairAccessible) ?? false
        isFree = try container.decodeIfPresent(Bool.self, forKey: .isFree) ?? true
        openingHours = try container.decodeIfPresent(String.self, forKey: .openingHours)
        phoneNumber = try container.decodeIfPresent(String.self, forKey: .phoneNumber)
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(address, forKey: .address)
        try container.encode(coordinate.latitude, forKey: .latitude)
        try container.encode(coordinate.longitude, forKey: .longitude)
        try container.encodeIfPresent(distance, forKey: .distance)
        try container.encode(isWheelchairAccessible, forKey: .isWheelchairAccessible)
        try container.encode(isFree, forKey: .isFree)
        try container.encodeIfPresent(openingHours, forKey: .openingHours)
        try container.encodeIfPresent(phoneNumber, forKey: .phoneNumber)
    }
}

class PublicToiletsViewModel: NSObject, ObservableObject {
    @Published var publicToilets: [PublicToilet] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var userLocation: CLLocation?
    @Published var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 0, longitude: 0), // Keine Default-Position
        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
    )
    @Published var searchRadius: Double = 3000 // Default 3km
    @Published var isManualLocation = false // Unterscheidet zwischen manueller und GPS-Position
    @Published var showOfflineAlert = false // Offline-Warnung
    @Published var isMapReady = false // Karte ist bereit für Anzeige
    @Published var selectedToilet: PublicToilet?
    @Published var showingToiletDetail = false
    
    private let locationManager = CLLocationManager()
    private var hasOptimizedRegion = false // Verhindert mehrfache Region-Optimierung
    private var lastLoadTime: Date = Date.distantPast // Für Debouncing
    
    override init() {
        super.init()
        setupLocationManager()
        // Entferne den automatischen API-Aufruf beim Init
    }
    
    private func setupLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters // Schneller als Best
        locationManager.distanceFilter = 100 // Aktualisiere nur bei 100m Änderung
        
        // Prüfe den aktuellen Berechtigungsstatus
        let status = locationManager.authorizationStatus
        print("[DEBUG] Standortberechtigung Status: \(status.rawValue)")
        
        switch status {
        case .notDetermined:
            print("[DEBUG] Fordere Standortberechtigung an")
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            print("[DEBUG] Standortberechtigung bereits erteilt - fordere sofort Standort an")
            locationManager.requestLocation()
        case .denied, .restricted:
            print("[DEBUG] Standortberechtigung verweigert")
            errorMessage = "Standortzugriff verweigert. Bitte in den Einstellungen aktivieren."
        @unknown default:
            break
        }
    }
    
    func requestLocation() {
        print("[DEBUG] Manuelle Standortanfrage")
        locationManager.requestLocation()
    }
    
    private func loadPublicToilets() {
        guard let userLocation = userLocation else {
            print("[DEBUG] Kein Standort verfügbar - warte auf Standort...")
            return
        }
        
        // Lade Toiletten für den aktuellen Standort
        loadToiletsForLocation(userLocation.coordinate)
    }
    
    func loadToiletsForLocation(_ coordinate: CLLocationCoordinate2D) {
        print("[DEBUG] Lade Toiletten für Standort: \(coordinate.latitude), \(coordinate.longitude) mit Radius: \(searchRadius)m")
        isLoading = true
        errorMessage = nil
        
        let radius = Int(searchRadius) // Dynamischer Radius
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        
        let query = """
        [out:json][timeout:25];
        (
          node["amenity"="toilets"](around:\(radius),\(lat),\(lon));
        );
        out body;
        """
        
        guard let url = URL(string: "https://overpass-api.de/api/interpreter") else {
            errorMessage = "Ungültige URL"
            isLoading = false
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = query.data(using: .utf8)
        
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.isLoading = false
                
                if let error = error {
                    print("[ERROR] Netzwerkfehler: \(error.localizedDescription)")
                    self?.errorMessage = "Netzwerkfehler: \(error.localizedDescription)"
                    
                    // Nur bei echten Netzwerkfehlern Offline-Warnung zeigen
                    if (error as NSError).code == NSURLErrorNotConnectedToInternet ||
                       (error as NSError).code == NSURLErrorNetworkConnectionLost ||
                       (error as NSError).code == NSURLErrorCannotConnectToHost {
                        self?.showOfflineAlert = true
                    }
                    return
                }
                
                guard let data = data else {
                    print("[ERROR] Keine Daten erhalten")
                    self?.errorMessage = "Keine Daten erhalten"
                    // Keine Offline-Warnung bei leeren Daten - könnte normal sein
                    return
                }
                
                do {
                    let osmResponse = try JSONDecoder().decode(OSMResponse.self, from: data)
                    print("[DEBUG] OSM API Response: \(osmResponse.elements.count) Elemente erhalten")
                    
                    let toilets = self?.parseOSMToilets(osmResponse) ?? []
                    print("[DEBUG] OSM API: \(toilets.count) Toiletten erfolgreich geparst")
                    
                    self?.publicToilets = toilets
                    
                    // Berechne Entfernungen sofort nach dem Laden
                    self?.calculateDistances()
                    self?.loadAddressesForToilets(toilets)
                    
                    // Optimiere Map-Region nur einmal
                    if !(self?.hasOptimizedRegion ?? false) {
                        self?.optimizeMapRegion()
                        self?.hasOptimizedRegion = true
                    }
                    
                } catch {
                    print("[ERROR] JSON Parse Error: \(error)")
                    self?.errorMessage = "Fehler beim Parsen der Daten: \(error.localizedDescription)"
                    // Keine Offline-Warnung bei Parse-Fehlern - das ist kein Netzwerkproblem
                }
            }
        }.resume()
    }
    
    func loadToiletsForRegion(_ region: MKCoordinateRegion) {
        // Debouncing: Verhindere zu viele API-Aufrufe
        let now = Date()
        if now.timeIntervalSince(lastLoadTime) < 2.0 { // Mindestens 2 Sekunden zwischen Aufrufen
            print("[DEBUG] Debouncing - überspringe API-Aufruf")
            return
        }
        lastLoadTime = now
        
        // Berechne den Mittelpunkt der aktuellen Kartenregion
        let centerCoordinate = region.center
        
        print("[DEBUG] Kartenausschnitt geändert - lade neue Toiletten für Region: \(centerCoordinate.latitude), \(centerCoordinate.longitude)")
        
        // Lade neue Toiletten für die aktuelle Kartenregion
        loadToiletsForLocation(centerCoordinate)
    }
    
    private func parseOSMToilets(_ response: OSMResponse) -> [PublicToilet] {
        var toilets: [PublicToilet] = []
        
        for element in response.elements {
            guard element.type == "node",
                  let lat = element.lat,
                  let lon = element.lon,
                  let tags = element.tags else { continue }
            
            let name = tags["name"] ?? "Öffentliche Toilette"
            let isWheelchairAccessible = tags["wheelchair"] == "yes"
            let isFree = tags["fee"] != "yes"
            let openingHours = tags["opening_hours"]
            let phoneNumber = tags["phone"]
            
            // Versuche Adresse aus OSM-Tags zu extrahieren
            let address = extractOSMAddress(from: tags) ?? "Adresse wird geladen..."
            
            let toilet = PublicToilet(
                name: name,
                address: address,
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                isWheelchairAccessible: isWheelchairAccessible,
                isFree: isFree,
                openingHours: openingHours,
                phoneNumber: phoneNumber
            )
            
            toilets.append(toilet)
        }
        
        return toilets
    }
    
    private func extractOSMAddress(from tags: [String: String]) -> String? {
        print("[DEBUG] OSM-Tags für Adresse: \(tags)")
        
        var addressComponents: [String] = []
        
        // Hausnummer
        if let housenumber = tags["addr:housenumber"] {
            addressComponents.append(housenumber)
            print("[DEBUG] Hausnummer gefunden: \(housenumber)")
        }
        
        // Straße
        if let street = tags["addr:street"] {
            addressComponents.append(street)
            print("[DEBUG] Straße gefunden: \(street)")
        }
        
        // Stadt
        if let city = tags["addr:city"] {
            addressComponents.append(city)
            print("[DEBUG] Stadt gefunden: \(city)")
        }
        
        // Postleitzahl
        if let postcode = tags["addr:postcode"] {
            addressComponents.append(postcode)
            print("[DEBUG] PLZ gefunden: \(postcode)")
        }
        
        // Alternative: Name des Ortes
        if addressComponents.isEmpty, let name = tags["name"] {
            print("[DEBUG] Keine Adresskomponenten, aber Name verfügbar: \(name)")
            // Wenn es eine spezifische Toilette ist, verwende den Namen
            if name.lowercased().contains("toilet") || name.lowercased().contains("wc") {
                print("[DEBUG] Name ist Toilette-spezifisch, verwende Reverse-Geocoding")
                return nil // Lass es durch Reverse-Geocoding generieren
            }
        }
        
        if addressComponents.isEmpty {
            print("[DEBUG] Keine Adresskomponenten gefunden")
            return nil
        }
        
        let fullAddress = addressComponents.joined(separator: ", ")
        print("[DEBUG] Vollständige OSM-Adresse: \(fullAddress)")
        return fullAddress
    }
    
    func calculateDistances() {
        guard let userLocation = userLocation else { 
            print("[DEBUG] Kein Benutzerstandort verfügbar für Entfernungsberechnung")
            return 
        }
        
        print("[DEBUG] Berechne Entfernungen für \(publicToilets.count) Toiletten vom Standort: \(userLocation.coordinate.latitude), \(userLocation.coordinate.longitude)")
        
        var updatedToilets: [PublicToilet] = []
        
        for toilet in publicToilets {
            let toiletLocation = CLLocation(latitude: toilet.coordinate.latitude, longitude: toilet.coordinate.longitude)
            let distance = userLocation.distance(from: toiletLocation)
            
            print("[DEBUG] Toilette '\(toilet.name)' bei (\(toilet.coordinate.latitude), \(toilet.coordinate.longitude)): \(Int(distance))m entfernt")
            
            let updatedToilet = PublicToilet(
                name: toilet.name,
                address: toilet.address,
                coordinate: toilet.coordinate,
                distance: distance,
                isWheelchairAccessible: toilet.isWheelchairAccessible,
                isFree: toilet.isFree,
                openingHours: toilet.openingHours,
                phoneNumber: toilet.phoneNumber
            )
            updatedToilets.append(updatedToilet)
        }
        
        // Aktualisiere die Liste und sortiere nach Entfernung
        publicToilets = updatedToilets.sorted { ($0.distance ?? Double.infinity) < ($1.distance ?? Double.infinity) }
        print("[DEBUG] \(publicToilets.count) Toiletten nach Entfernung sortiert")
        
        // Debug: Zeige alle Entfernungen
        for toilet in publicToilets {
            print("[DEBUG] Finale Entfernung für '\(toilet.name)': \(toilet.distance?.description ?? "nil")")
        }
    }
    
    private func loadAddressesForToilets(_ toilets: [PublicToilet]) {
        print("[DEBUG] Starte Adressladung für \(toilets.count) Toiletten")
        
        let toiletsToGeocode = toilets.filter { $0.address == "Adresse wird geladen..." }.count
        print("[DEBUG] Adressladung gestartet für \(toiletsToGeocode) von \(toilets.count) Toiletten")
        
        if toiletsToGeocode == 0 {
            print("[DEBUG] Keine Adressen zu laden - berechne Entfernungen sofort")
            calculateDistances()
            return
        }
        
        var processedCount = 0
        
        for (index, toilet) in toilets.enumerated() {
            if toilet.address == "Adresse wird geladen..." {
                print("[DEBUG] Lade Adresse für Toilette \(index): \(toilet.name) bei \(toilet.coordinate.latitude), \(toilet.coordinate.longitude)")
                
                let location = CLLocation(latitude: toilet.coordinate.latitude, longitude: toilet.coordinate.longitude)
                let geocoder = CLGeocoder()
                
                // Rate-Limiting: 0.5s Verzögerung zwischen Anfragen
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(processedCount) * 0.5) {
                    geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, error in
                        DispatchQueue.main.async {
                            processedCount += 1
                            
                            if let error = error {
                                print("[DEBUG] Geocoding Fehler für \(toilet.name): \(error.localizedDescription)")
                                return
                            }
                            
                            if let placemark = placemarks?.first {
                                let address = [
                                    placemark.thoroughfare,
                                    placemark.subThoroughfare,
                                    placemark.locality,
                                    placemark.postalCode
                                ].compactMap { $0 }.joined(separator: ", ")
                                
                                if !address.isEmpty {
                                    print("[DEBUG] Adresse gefunden für \(toilet.name): \(address)")
                                    
                                    // Finde und aktualisiere die Toilette in der Liste
                                    if let currentIndex = self?.publicToilets.firstIndex(where: { $0.name == toilet.name && $0.coordinate.latitude == toilet.coordinate.latitude }) {
                                        // Berechne die Entfernung neu, da sich der Standort geändert haben könnte
                                        let currentDistance = self?.userLocation?.distance(from: CLLocation(latitude: toilet.coordinate.latitude, longitude: toilet.coordinate.longitude))
                                        
                                        self?.publicToilets[currentIndex] = PublicToilet(
                                            name: toilet.name,
                                            address: address,
                                            coordinate: toilet.coordinate,
                                            distance: currentDistance,
                                            isWheelchairAccessible: toilet.isWheelchairAccessible,
                                            isFree: toilet.isFree,
                                            openingHours: toilet.openingHours,
                                            phoneNumber: toilet.phoneNumber
                                        )
                                        print("[DEBUG] Toilette '\(toilet.name)' aktualisiert - neue Adresse: \(address), Entfernung: \(currentDistance?.description ?? "nil")")
                                    }
                                }
                            }
                            
                            // Nach dem letzten Geocoding-Aufruf die Entfernungen neu berechnen
                            if processedCount == toiletsToGeocode {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                    print("[DEBUG] Alle Adressen geladen - berechne Entfernungen neu")
                                    self?.calculateDistances()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    private func optimizeMapRegion() {
        guard !publicToilets.isEmpty else { return }
        
        var minLat = Double.infinity
        var maxLat = -Double.infinity
        var minLon = Double.infinity
        var maxLon = -Double.infinity
        
        for toilet in publicToilets {
            minLat = min(minLat, toilet.coordinate.latitude)
            maxLat = max(maxLat, toilet.coordinate.latitude)
            minLon = min(minLon, toilet.coordinate.longitude)
            maxLon = max(maxLon, toilet.coordinate.longitude)
        }
        
        let centerLat = (minLat + maxLat) / 2
        let centerLon = (minLon + maxLon) / 2
        let latDelta = (maxLat - minLat) * 1.2 // 20% Padding
        let lonDelta = (maxLon - minLon) * 1.2 // 20% Padding
        
        let newRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: max(latDelta, 0.01), longitudeDelta: max(lonDelta, 0.01))
        )
        
        print("[DEBUG] Kartenregion optimiert: Center(\(centerLat), \(centerLon)), Span(\(latDelta), \(lonDelta))")
        region = newRegion
    }
    
    func formatDistance(_ distance: Double?) -> String {
        guard let distance = distance else { 
            print("[DEBUG] Entfernung ist nil - zeige 'Unbekannt'")
            return "Unbekannt" 
        }
        
        if distance < 1000 {
            let formattedDistance = "\(Int(distance))m"
            print("[DEBUG] Formatierte Entfernung: \(distance)m -> \(formattedDistance)")
            return formattedDistance
        } else {
            let formattedDistance = String(format: "%.1fkm", distance / 1000)
            print("[DEBUG] Formatierte Entfernung: \(distance)m -> \(formattedDistance)")
            return formattedDistance
        }
    }
    
    func selectToilet(_ toilet: PublicToilet) {
        print("[DEBUG] selectToilet aufgerufen für: \(toilet.name)")
        print("[DEBUG] Vor selectToilet: showingToiletDetail = \(showingToiletDetail), selectedToilet = \(selectedToilet?.name ?? "nil")")
        
        DispatchQueue.main.async {
            self.selectedToilet = toilet
            self.showingToiletDetail = true
            print("[DEBUG] Nach selectToilet: showingToiletDetail = \(self.showingToiletDetail), selectedToilet = \(self.selectedToilet?.name ?? "nil")")
            
            // Zusätzliche Bestätigung nach kurzer Verzögerung
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("[DEBUG] Bestätigung: showingToiletDetail = \(self.showingToiletDetail), selectedToilet = \(self.selectedToilet?.name ?? "nil")")
            }
        }
    }
    
    func setManualLocation(_ coordinate: CLLocationCoordinate2D) {
        print("[DEBUG] Manuelle Position gesetzt: \(coordinate.latitude), \(coordinate.longitude)")
        isManualLocation = true
        
        // Erstelle eine CLLocation für die manuelle Position
        let manualLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        userLocation = manualLocation
        
        // Zentriere die Karte auf die neue Position
        withAnimation(.easeInOut(duration: 0.5)) {
            region.center = coordinate
        }
        
        // Lade IMMER neue Toiletten für die neue Position
        // Das ist wichtig, da der User eine neue Position gewählt hat
        loadToiletsForLocation(coordinate)
    }
    
    func returnToGPSLocation() {
        print("[DEBUG] Kehre zur GPS-Position zurück")
        isManualLocation = false
        
        // Wenn bereits ein GPS-Standort vorhanden ist, verwende diesen sofort
        if let currentGPSLocation = locationManager.location {
            print("[DEBUG] Verwende aktuellen GPS-Standort: \(currentGPSLocation.coordinate.latitude), \(currentGPSLocation.coordinate.longitude)")
            userLocation = currentGPSLocation
            
            withAnimation(.easeInOut(duration: 0.5)) {
                region.center = currentGPSLocation.coordinate
            }
            
            // Lade Toiletten für die GPS-Position
            loadToiletsForLocation(currentGPSLocation.coordinate)
        } else {
            print("[DEBUG] Kein aktueller GPS-Standort verfügbar - fordere neuen an")
            // Fordere einen neuen GPS-Standort an
            locationManager.requestLocation()
            // Der neue Standort wird über den LocationManager-Delegate geladen
        }
    }
}

extension PublicToiletsViewModel: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { 
            print("[DEBUG] Keine Standortdaten erhalten")
            return 
        }
        
        print("[DEBUG] Standort erhalten: \(location.coordinate.latitude), \(location.coordinate.longitude)")
        userLocation = location
        
        // Karte ist jetzt bereit für Anzeige
        isMapReady = true
        
        // Nur Toiletten laden, wenn es nicht eine manuelle Position ist
        // oder wenn wir explizit zur GPS-Position zurückkehren
        if !isManualLocation {
            print("[DEBUG] GPS-Standort - lade Toiletten")
            loadPublicToilets()
        } else {
            print("[DEBUG] Manueller Standort - überspringe automatisches Laden")
        }
        
        // Berechne Entfernungen neu, falls bereits Toiletten geladen sind
        if !publicToilets.isEmpty {
            calculateDistances()
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[ERROR] Standortfehler: \(error.localizedDescription)")
        errorMessage = "Standort konnte nicht ermittelt werden: \(error.localizedDescription)"
        isLoading = false
    }
    
    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        print("[DEBUG] Standortberechtigung geändert: \(status.rawValue)")
        
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            print("[DEBUG] Standortberechtigung erteilt - fordere Standort an")
            errorMessage = nil
            requestLocation()
        case .denied, .restricted:
            print("[DEBUG] Standortberechtigung verweigert")
            errorMessage = "Standortzugriff verweigert. Bitte in den Einstellungen aktivieren."
            isLoading = false
        case .notDetermined:
            print("[DEBUG] Standortberechtigung noch nicht bestimmt")
            break
        @unknown default:
            break
        }
    }
}

struct PublicToiletsView: View {
    @StateObject private var viewModel = PublicToiletsViewModel()
    
    var body: some View {
        NavigationView {
            ZStack {
                // Hintergrund
                LinearGradient(
                    gradient: Gradient(colors: [
                        Color("bg-color"),  // bg-color oben
                        Color.white        // Weiß unten
                    ]),
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                
                // Karte
                VStack(spacing: 0) {
                    mapView
                }
            }
            .navigationTitle("Öffentliche Toiletten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        // Verwende die neue Funktion, um zur GPS-Position zurückzukehren
                        viewModel.returnToGPSLocation()
                    }) {
                        Image(systemName: viewModel.userLocation != nil ? "location.fill" : "location")
                            .foregroundColor(viewModel.userLocation != nil ? .blue : .gray)
                    }
                }
            }
            .alert("Keine Internetverbindung", isPresented: $viewModel.showOfflineAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Bitte überprüfe deine Internetverbindung und versuche es erneut.")
            }
            .sheet(isPresented: $viewModel.showingToiletDetail) {
                if let selectedToilet = viewModel.selectedToilet {
                    ToiletDetailView(toilet: selectedToilet)
                } else {
                    Text("Fehler beim Laden der Details")
                        .navigationTitle("Fehler")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("Schließen") {
                                    viewModel.showingToiletDetail = false
                                }
                            }
                        }
                }
            }
        }
        .onAppear {
            viewModel.requestLocation()
        }
    }
    
    private var mapView: some View {
        Group {
            if viewModel.isMapReady {
                ZStack {
                    Map(coordinateRegion: $viewModel.region, showsUserLocation: false, annotationItems: allAnnotations) { item in
                        MapAnnotation(coordinate: item.coordinate) {
                            if item.isUserLocation {
                                UserLocationPin()
                                    .environmentObject(viewModel)
                                    .id("userLocation_\(item.coordinate.latitude)_\(item.coordinate.longitude)")
                            } else {
                                FloatingToiletPin(toilet: item.toilet!) {
                                    print("[DEBUG] MapAnnotation: onTap für \(item.toilet!.name) aufgerufen")
                                    viewModel.selectToilet(item.toilet!)
                                }
                                .id("toilet_\(item.toilet!.id)")
                                .onTapGesture {
                                    print("[DEBUG] MapAnnotation: Direkte onTapGesture für \(item.toilet!.name)")
                                    viewModel.selectToilet(item.toilet!)
                                }
                            }
                        }
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .onTapGesture { _ in
                        // Verwende die aktuelle Kartenmitte als Tap-Position
                        // Hinweis: Für präzise Tap-Positionen verschiebe die Karte zuerst
                        // und tippe dann erneut
                        let coordinate = viewModel.region.center
                        viewModel.setManualLocation(coordinate)
                    }
                    .onMapCameraChange { context in
                        // Lade neue Toiletten basierend auf dem neuen Kartenausschnitt
                        viewModel.loadToiletsForRegion(context.region)
                    }
                    
                    // Umkreissuche Information
                    VStack {
                        HStack {
                            Spacer()
                            Text("Umkreissuche: 3 Km")
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundColor(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.9))
                                .cornerRadius(6)
                                .padding(.top, 8)
                                .padding(.trailing, 12)
                        }
                        Spacer()
                    }
                }
            } else {
                // Lade-Screen statt Dummy-Karte
                VStack {
                    Spacer()
                    ProgressView("Lade Karte...")
                        .scaleEffect(1.2)
                    Text("Warte auf Standort...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGray6))
            }
        }
    }
    
    private var allAnnotations: [MapAnnotationItem] {
        var annotations: [MapAnnotationItem] = []
        
        // Füge Benutzerposition hinzu, falls verfügbar
        if let userLocation = viewModel.userLocation {
            annotations.append(MapAnnotationItem(
                coordinate: userLocation.coordinate,
                isUserLocation: true,
                toilet: nil
            ))
        }
        
        // Füge Toiletten hinzu
        for toilet in viewModel.publicToilets {
            annotations.append(MapAnnotationItem(
                coordinate: toilet.coordinate,
                isUserLocation: false,
                toilet: toilet
            ))
        }
        
        return annotations
    }
    
    private func openInMaps(toilet: PublicToilet) {
        let coordinate = toilet.coordinate
        let mapItem = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        mapItem.name = toilet.name
        mapItem.openInMaps(launchOptions: nil)
    }
}

struct FloatingToiletPin: View {
    let toilet: PublicToilet
    let onTap: () -> Void
    @State private var isAnimating = false
    @State private var isPressed = false
    
    var body: some View {
        VStack(spacing: 0) {
            // Haupt-Pin (schwebend)
            ZStack {
                // Äußerer Ring (Pulsier-Animation)
                Circle()
                    .fill(toilet.isFree ? Color.green.opacity(0.3) : Color.orange.opacity(0.3))
                    .frame(width: isAnimating ? 60 : 40, height: isAnimating ? 60 : 40)
                    .scaleEffect(isAnimating ? 1.2 : 1.0)
                    .opacity(isAnimating ? 0.0 : 0.8)
                    .animation(
                        Animation.easeInOut(duration: 2.0)
                            .repeatForever(autoreverses: false),
                        value: isAnimating
                    )
                
                // Haupt-Pin
                Circle()
                    .fill(.white)
                    .frame(width: 48, height: 48)
                    .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 3)
                    .overlay(Circle().stroke(toilet.isFree ? Color.green : Color.orange, lineWidth: 3))
                    .scaleEffect(isPressed ? 0.9 : 1.0)
                    .animation(.easeInOut(duration: 0.1), value: isPressed)
                
                // Toilet-Icon
                Image(systemName: "toilet")
                    .foregroundColor(toilet.isFree ? .green : .orange)
                    .font(.system(size: 20, weight: .medium))
                    .scaleEffect(isPressed ? 0.9 : 1.0)
                    .animation(.easeInOut(duration: 0.1), value: isPressed)
            }
            
            // Pfeil der auf den Punkt zeigt
            Triangle()
                .fill(toilet.isFree ? Color.green : Color.orange)
                .frame(width: 12, height: 8)
                .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
                .offset(y: -1)
            
            // Name nur anzeigen, wenn es nicht "Öffentliche Toilette" ist
            if toilet.name != "Öffentliche Toilette" {
                Text(toilet.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.95))
                            .shadow(color: .black.opacity(0.2), radius: 3, x: 0, y: 2)
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .lineLimit(1)
                    .scaleEffect(isPressed ? 0.95 : 1.0)
                    .animation(.easeInOut(duration: 0.1), value: isPressed)
                    .offset(y: 4)
            }
        }
        .onTapGesture {
            print("[DEBUG] FloatingToiletPin: Tap erkannt für \(toilet.name)")
            let impactFeedback = UIImpactFeedbackGenerator(style: .light)
            impactFeedback.impactOccurred()
            
            withAnimation(.easeInOut(duration: 0.1)) {
                isPressed = true
            }
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.easeInOut(duration: 0.1)) {
                    isPressed = false
                }
                print("[DEBUG] FloatingToiletPin: onTap() wird aufgerufen")
                onTap()
            }
        }
        .contentShape(Rectangle()) // Wichtig: Definiert den tappbaren Bereich
        .allowsHitTesting(true) // Explizit Hit-Testing aktivieren
        .simultaneousGesture(TapGesture().onEnded { _ in
            print("[DEBUG] FloatingToiletPin: Simultaneous Tap erkannt für \(toilet.name)")
            onTap()
        })
        .onAppear {
            isAnimating = true
        }
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct ToiletDetailView: View {
    let toilet: PublicToilet
    @Environment(\.dismiss) private var dismiss
    @State private var walkingTime: String = "Berechne..."
    @State private var drivingTime: String = "Berechne..."
    @State private var isLoadingTimes = true
    
    private func formatDistance(_ distance: Double?) -> String {
        guard let distance = distance else { 
            return "Unbekannt" 
        }
        
        if distance < 1000 {
            return "\(Int(distance))m"
        } else {
            return String(format: "%.1fkm", distance / 1000)
        }
    }
    
    private func calculateTravelTimes() {
        // Verwende den aktuellen Standort aus dem ViewModel
        // Da wir keinen direkten Zugriff haben, verwenden wir die Entfernung aus der Toilette
        guard let distance = toilet.distance else {
            walkingTime = "Entfernung unbekannt"
            drivingTime = "Entfernung unbekannt"
            isLoadingTimes = false
            return
        }
        
        let distanceInKm = distance / 1000 // in km
        
        // Berechne zu Fuß (ca. 5 km/h)
        let walkingSpeed = 5.0 // km/h
        let walkingMinutes = max(1, Int((distanceInKm / walkingSpeed) * 60)) // Mindestens 1 Minute
        walkingTime = "\(walkingMinutes) Min"
        
        // Berechne mit Auto (ca. 30 km/h im Stadtverkehr)
        let drivingSpeed = 30.0 // km/h
        let drivingMinutes = max(1, Int((distanceInKm / drivingSpeed) * 60)) // Mindestens 1 Minute
        drivingTime = "\(drivingMinutes) Min"
        
        isLoadingTimes = false
    }
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Header mit Icon und Name
                    HStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(toilet.isFree ? Color.green.opacity(0.1) : Color.orange.opacity(0.1))
                                .frame(width: 60, height: 60)
                            
                            Image(systemName: "toilet")
                                .foregroundColor(toilet.isFree ? .green : .orange)
                                .font(.system(size: 28, weight: .medium))
                        }
                        
                        VStack(alignment: .leading, spacing: 4) {
                            Text(toilet.name)
                                .font(.title2)
                                .fontWeight(.bold)
                            
                            Text(toilet.address)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        
                        Spacer()
                    }
                    .padding(.horizontal)
                    
                    // Details
                    VStack(spacing: 16) {
                        // Entfernung
                        HStack {
                            Image(systemName: "location")
                                .foregroundColor(.blue)
                            Text("Entfernung")
                                .fontWeight(.medium)
                            Spacer()
                            Text(formatDistance(toilet.distance))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal)
                        
                        // Reisezeit zu Fuß
                        HStack {
                            Image(systemName: "figure.walk")
                                .foregroundColor(.green)
                            Text("Zu Fuß")
                                .fontWeight(.medium)
                            Spacer()
                            if isLoadingTimes {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Text(walkingTime)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal)
                        
                        // Reisezeit mit Auto
                        HStack {
                            Image(systemName: "car")
                                .foregroundColor(.blue)
                            Text("Mit Auto")
                                .fontWeight(.medium)
                            Spacer()
                            if isLoadingTimes {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Text(drivingTime)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal)
                        
                        // Rollstuhlgerecht
                        if toilet.isWheelchairAccessible {
                            HStack {
                                Image(systemName: "figure.roll")
                                    .foregroundColor(.blue)
                                Text("Rollstuhlgerecht")
                                    .fontWeight(.medium)
                                Spacer()
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                            }
                            .padding(.horizontal)
                        }
                        
                        // Kosten
                        HStack {
                            Image(systemName: "eurosign")
                                .foregroundColor(toilet.isFree ? .green : .orange)
                            Text("Kosten")
                                .fontWeight(.medium)
                            Spacer()
                            Text(toilet.isFree ? "Kostenlos" : "Kostenpflichtig")
                                .foregroundColor(toilet.isFree ? .green : .orange)
                        }
                        .padding(.horizontal)
                        
                        // Öffnungszeiten
                        if let openingHours = toilet.openingHours {
                            HStack {
                                Image(systemName: "clock")
                                    .foregroundColor(.blue)
                                Text("Öffnungszeiten")
                                    .fontWeight(.medium)
                                Spacer()
                                Text(openingHours)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal)
                        }
                        
                        // Telefonnummer
                        if let phoneNumber = toilet.phoneNumber {
                            HStack {
                                Image(systemName: "phone")
                                    .foregroundColor(.blue)
                                Text("Telefon")
                                    .fontWeight(.medium)
                                Spacer()
                                Text(phoneNumber)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal)
                        }
                    }
                    
                    // Route Button
                    VStack(spacing: 12) {
                        Button(action: {
                            // Route zur Toilette anzeigen
                            let coordinate = toilet.coordinate
                            let mapItem = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
                            mapItem.name = toilet.name
                            
                            // Öffne Apple Maps mit Route
                            let launchOptions = [
                                MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
                            ]
                            mapItem.openInMaps(launchOptions: launchOptions)
                        }) {
                            HStack {
                                Image(systemName: "arrow.triangle.turn.up.right.circle")
                                Text("Route anzeigen")
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Schließen") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                print("[DEBUG] ToiletDetailView: onAppear für \(toilet.name)")
                calculateTravelTimes()
            }
        }
    }
}

// MARK: - Map Annotation Item
struct MapAnnotationItem: Identifiable {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
    let isUserLocation: Bool
    let toilet: PublicToilet?
}

// MARK: - User Location Pin
struct UserLocationPin: View {
    @State private var profileImage: UIImage? = nil
    @State private var nickname: String = ""
    @State private var isAnimating = false
    @EnvironmentObject var viewModel: PublicToiletsViewModel
    
    var body: some View {
        ZStack {
            // Äußerer Ring (Pulsier-Animation) - kleiner gemacht
            Circle()
                .fill(viewModel.isManualLocation ? Color.orange.opacity(0.3) : Color.blue.opacity(0.3))
                .frame(width: isAnimating ? 60 : 45, height: isAnimating ? 60 : 45)
                .scaleEffect(isAnimating ? 1.2 : 1.0)
                .opacity(isAnimating ? 0.0 : 0.8)
                .animation(
                    Animation.easeInOut(duration: 2.0)
                        .repeatForever(autoreverses: false),
                    value: isAnimating
                )
            
            // Haupt-Pin - kleiner gemacht
            Circle()
                .fill(.white)
                .frame(width: 36, height: 36)
                .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
                .overlay(Circle().stroke(viewModel.isManualLocation ? Color.orange : Color.blue, lineWidth: 2))
            
            // Profilbild oder Fallback - kleiner gemacht
            if let profileImage = profileImage {
                Image(uiImage: profileImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())
            } else {
                // Fallback: Erster Buchstabe des Nicknames
                Text(nickname.isEmpty ? "?" : String(nickname.prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(viewModel.isManualLocation ? .orange : .blue)
            }
        }
        .id("userLocationPin") // Stabile ID um Zucken zu vermeiden
        .onAppear {
            loadProfileData()
            isAnimating = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileImageUpdated)) { _ in
            // Lade das Profilbild neu, wenn es aktualisiert wurde
            loadProfileData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileDeleted)) { _ in
            // Profil wurde gelöscht - setze Profilbild und Nickname zurück
            print("[DEBUG] UserLocationPin: Empfange profileDeleted - setze Profilbild und Nickname zurück")
            profileImage = nil
            nickname = ""
        }
    }
    
    private func loadProfileData() {
        // Lade Nickname sofort aus UserDefaults (schnell)
        let savedNickname = UserDefaults.standard.string(forKey: "nickname") ?? ""
        
        // Prüfe ob Profil gelöscht wurde (kein Nickname = gelöschtes Profil)
        if savedNickname.isEmpty {
            print("[DEBUG] UserLocationPin: Kein Nickname gefunden - Profil wurde gelöscht")
            nickname = ""
            profileImage = nil
            return
        }
        
        nickname = savedNickname
        
        // Prüfe zuerst den Cache - das sollte das Profilbild sofort laden
        if let cachedImage = AppData.shared.cachedProfileImage {
            profileImage = cachedImage
            print("[DEBUG] UserLocationPin: Profilbild aus Cache geladen")
            return
        }
        
        // Prüfe UserDefaults für Profilbild (nach Profil-Löschung sollte das leer sein)
        if let imageData = CloudKitManager.shared.loadProfileImageData(),
           let image = UIImage(data: imageData) {
            profileImage = image
            print("[DEBUG] UserLocationPin: Profilbild aus UserDefaults geladen")
            return
        }
        
        // Nur wenn das Profilbild nicht im Cache ist und ein Nickname existiert, starte Vorladung
        if profileImage == nil && !nickname.isEmpty {
            print("[DEBUG] UserLocationPin: Profilbild nicht im Cache - starte Vorladung")
            CloudKitManager.shared.preloadProfileImage()
            
            // Warte kurz und prüfe dann erneut den Cache
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if let cachedImage = AppData.shared.cachedProfileImage {
                    self.profileImage = cachedImage
                    print("[DEBUG] UserLocationPin: Profilbild nach Vorladung aus Cache geladen")
                }
            }
        }
    }
}


