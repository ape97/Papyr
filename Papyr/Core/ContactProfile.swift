import Foundation

/// What a form field asks for, as far as the own contact details can answer it.
enum ContactKey: String, CaseIterable {
    case givenName, familyName, fullName, familyGiven, street, houseNumber, postalCode, city, postalCity, country, fullAddress
    case email, phone, mobile, birthday, company, jobTitle, today, placeDate

    var title: String {
        switch self {
        case .givenName: "First Name"
        case .familyName: "Last Name"
        case .fullName: "Full Name"
        case .familyGiven: "Last, First"
        case .street: "Street"
        case .houseNumber: "House Number"
        case .postalCode: "Postal Code"
        case .city: "City"
        case .postalCity: "Postal Code and City"
        case .country: "Country"
        case .fullAddress: "Address"
        case .email: "Email"
        case .phone: "Phone"
        case .mobile: "Mobile"
        case .birthday: "Date of Birth"
        case .company: "Company"
        case .jobTitle: "Job Title"
        case .today: "Today"
        case .placeDate: "Place and Date"
        }
    }
}

/// The user's own details. Stored only when typed in by hand; values are never logged.
struct ContactProfile: Codable, Equatable {
    var givenName = "", familyName = "", street = "", houseNumber = "", postalCode = "", city = "", country = ""
    var email = "", phone = "", mobile = "", birthday = "", company = "", jobTitle = ""

    static let fields: [(WritableKeyPath<ContactProfile, String>, String)] = [
        (\.givenName, "First Name"), (\.familyName, "Last Name"), (\.street, "Street"), (\.houseNumber, "House Number"),
        (\.postalCode, "Postal Code"), (\.city, "City"), (\.country, "Country"), (\.email, "Email"), (\.phone, "Phone"),
        (\.mobile, "Mobile"), (\.birthday, "Date of Birth"), (\.company, "Company"), (\.jobTitle, "Job Title"),
    ]

    var isEmpty: Bool { self == ContactProfile() }

    /// These details, with gaps taken from `base`.
    func filled(from base: ContactProfile) -> ContactProfile {
        var out = self
        for (path, _) in Self.fields where out[keyPath: path].isEmpty { out[keyPath: path] = base[keyPath: path] }
        return out
    }

    /// "Sample Road 12a" -> ("Sample Road", "12a"); no trailing number: the whole line is the street.
    static func splitStreet(_ line: String) -> (street: String, number: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let m = t.wholeMatch(of: /(.*\S)\s+(\d+\s?[A-Za-z]?(?:\s?[-\/]\s?\d+[A-Za-z]?)?)/) else { return (t, "") }
        return (String(m.1), String(m.2))
    }

    /// Text for a field, nil when unknown. `separateNumber`: the form has its own house number field.
    func value(for key: ContactKey, separateNumber: Bool = false, today: Date = Date()) -> String? {
        func join(_ parts: [String], _ sep: String = " ") -> String { parts.filter { !$0.isEmpty }.joined(separator: sep) }
        let split = houseNumber.isEmpty ? Self.splitStreet(street) : (street, houseNumber)
        let line = join([split.0, split.1])
        let date = today.formatted(date: .numeric, time: .omitted)
        let out: String
        switch key {
        case .givenName: out = givenName
        case .familyName: out = familyName
        case .fullName: out = join([givenName, familyName])
        case .familyGiven: out = join([familyName, givenName], ", ")
        case .street: out = separateNumber ? split.0 : line
        case .houseNumber: out = split.1
        case .postalCode: out = postalCode
        case .city: out = city
        case .postalCity: out = join([postalCode, city])
        case .country: out = country
        case .fullAddress: out = join([line, join([postalCode, city])], ", ")
        case .email: out = email
        case .phone: out = phone.isEmpty ? mobile : phone
        case .mobile: out = mobile.isEmpty ? phone : mobile
        case .birthday: out = birthday
        case .company: out = company
        case .jobTitle: out = jobTitle
        case .today: out = date
        case .placeDate: out = city.isEmpty ? "" : city + ", " + date
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Storage

    static var defaultFolder: URL {
        if let dir = ProcessInfo.processInfo.environment["PAPYR_PROFILE_DIR"] { return URL(fileURLWithPath: dir) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Papyr")
    }

    private static func file(_ folder: URL) -> URL { folder.appendingPathComponent("MyDetails.json") }

    static func load(from folder: URL = defaultFolder) -> ContactProfile {
        (try? Data(contentsOf: file(folder))).flatMap { try? JSONDecoder().decode(ContactProfile.self, from: $0) } ?? ContactProfile()
    }

    /// Readable by the owner only; empty details remove the file.
    func save(to folder: URL = defaultFolder) throws {
        let url = Self.file(folder), fm = FileManager.default
        guard !isEmpty else { if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }; return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = folder.appendingPathComponent("." + UUID().uuidString)
        guard fm.createFile(atPath: tmp.path, contents: try JSONEncoder().encode(self), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, url.path) == 0 else { try? fm.removeItem(at: tmp); throw CocoaError(.fileWriteUnknown) }
    }
}

/// Maps the label next to a field to the detail it asks for (German, English, basics of French, Spanish, Italian).
enum ContactLabel {
    /// Lower case, no diacritics, split into words.
    static func words(_ s: String) -> [String] {
        s.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let table: [(ContactKey, String)] = [
        (.givenName, "vorname, vornamen, first name, first names, given name, given names, forename, prenom, nombre, nombre de pila, nome"),
        (.familyName, "nachname, familienname, zuname, last name, family name, surname, nom de famille, apellido, apellidos, cognome"),
        (.fullName, "name, full name, your name, ihr name, vor und nachname, vor und zuname, vor und familienname, first name last name, first name and last name, given name and surname, given names and surname, vorname name, vorname nachname, vorname und name, vorname und nachname, first and last name, nom, nombre y apellidos, nome e cognome, nombre completo"),
        (.familyGiven, "name vorname, name vornamen, nachname vorname, nachname vornamen, familienname vorname, familienname vornamen, name und vorname, name und vornamen, surname given name, surname given names, last name given name, family name given name, family name first name, last name first name, surname first name, nom prenom, nom et prenom, apellidos y nombre, cognome e nome, cognome nome"),
        (.street, "strasse, strasse hausnummer, strasse und hausnummer, strasse haus nr, strasse nr, strasse hnr, street, street address, street and number, street and house number, address line 1, rue, calle, via"),
        (.houseNumber, "hausnummer, haus nr, hausnr, hnr, house number, house no, numero civico"),
        (.postalCode, "plz, postleitzahl, postal code, zip, zip code, postcode, code postal, codigo postal, cap"),
        (.city, "ort, wohnort, stadt, city, town, ville, ciudad, citta, localidad"),
        (.postalCity, "plz ort, plz und ort, plz wohnort, plz und wohnort, plz stadt, postleitzahl ort, postleitzahl und ort, zip city, zip and city, postal code city, postal code and city, city state zip, city zip, code postal ville"),
        (.country, "land, country, pays, pais, paese"),
        (.fullAddress, "anschrift, adresse, address, wohnanschrift, postanschrift, mailing address, home address, direccion, indirizzo, strasse plz ort, strasse hausnummer plz ort"),
        (.email, "e mail, email, mail, e mail adresse, e mail anschrift, email adresse, email address, e mail address, courriel, correo electronico, posta elettronica"),
        (.phone, "telefon, telefonnummer, tel, tel nr, phone, phone number, telephone, telephone number, rufnummer, telefono, festnetz"),
        (.mobile, "mobil, mobilnummer, mobil nr, handy, handynummer, mobile, mobile number, mobile phone, cell phone, mobiltelefon, portable, movil, cellulare"),
        (.birthday, "geburtsdatum, datum der geburt, geb am, geburtstag, geboren am, date of birth, birth date, birthday, dob, date de naissance, fecha de nacimiento, data di nascita"),
        (.company, "firma, unternehmen, company, company name, firmenname, name der firma, organisation, organization, societe, empresa, azienda"),
        (.jobTitle, "beruf, berufsbezeichnung, position, job title, occupation, profession, profesion, professione"),
        (.today, "datum, date, fecha, heutiges datum, today s date, unterschriftsdatum"),
        (.placeDate, "ort datum, datum ort, ort und datum, place date, place and date, date and place, lieu et date, lugar y fecha, luogo e data"),
    ]

    private static let keywords: [(words: [String], key: ContactKey, weight: Int)] = table.flatMap { key, list in
        list.split(separator: ",").map { let w = words(String($0)); return (w, key, w.joined().count) }
    }

    /// Words that hand the field to another person or organisation.
    private static let foreign: Set<String> = Set("""
        kind kindes kinder child children arbeitgeber arbeitgebers employer ehepartner ehepartners ehegatte ehegatten partner partners \
        partnerin spouse mutter vater mother father parent parents eltern guardian erziehungsberechtigte erziehungsberechtigten \
        vormund notfall notfallkontakt emergency kontaktperson bank bankname kreditinstitut institut schule school arzt arztes doctor \
        versicherung insurer insurance vermieter landlord vertreter bevollmachtigte bevollmachtigten representative witness zeuge \
        tier tieres pet empfanger recipient beneficiary enfant conjoint pere mere employeur hijo hija madre padre conyuge figlio \
        coniuge datore verein vereins erziehungsberechtigter sorgeberechtigte sorgeberechtigten sorgeberechtigter kin \
        krankenkasse hausarzt hausarztes ehemann ehemanns ehemannes ehefrau gatte gattin sohn sohnes sohne tochter \
        lebenspartner lebenspartners lebenspartnerin lebensgefahrte lebensgefahrtin geschwister bruder schwester \
        wife husband son sons daughter daughters brother sister sibling \
        vaters mutters vormunds vormundes vermieters vermieterin vertreters vertreterin zeugen zeugin ansprechpartner ansprechpartners \
        ansprechpartnerin ansprechperson ehegattin ehegattinnen gatten lebensgefahrten bruders kindesvater kindesvaters kindesmutter \
        arbeitgeberin arztin hausarztin bevollmachtigter angehorige angehorigen angehoriger betreuer betreuers betreuerin begleitperson \
        notfalls empfangers empfangerin banken versicherers versicherer parents fathers mothers guardians
        """.split(separator: " ").map(String.init))

    /// Words that may stand around "name" or "date" without changing what is asked, who the user is in a form included.
    private static let filler: Set<String> = Set("""
        the applicant insured patient student tenant participant member holder owner account antragsteller antragstellers \
        antragstellerin versicherten versicherte teilnehmers teilnehmerin mitglieds mieters mieterin patienten patientin \
        kontoinhabers kontoinhaberin demandeur solicitante richiedente \
        of der die das des den dem de du del di ihr ihre your my complete vollstandiger vollstandige bitte please in \
        block capitals letters print printed druckbuchstaben druckschrift blockschrift heute heutiges current \
        tt mm jj jjjj dd yy yyyy unterschrift signature signing
        """.split(separator: " ").map(String.init))

    /// Words that may stand around any other detail ("Telefon tagsüber (optional)").
    private static let remark: Set<String> = Set("""
        optional freiwillig freiwillige angabe angaben required pflichtfeld falls vorhanden ggf wenn if any available fur for ruckfragen \
        tagsuber abends privat private privatadresse geschaftlich dienstlich home work daytime evening day night contact kontakt \
        aktuelle aktueller aktuelles current permanent residence residential erreichbar unter rufname geburtsname maiden line \
        nr no nummer number state bundesland province county staat in at und and or oder et y e bei mit with inkl including vorwahl \
        area code legal person personal personliche main haupt primary mr mrs ms herr frau
        """.split(separator: " ").map(String.init))

    private static let known = filler.union(remark).union(keywords.flatMap(\.words))

    /// Words in a heading that lead back to the user's own part of a form.
    private static let section: Set<String> = Set("""
        angaben daten person personliche personlichen antragsteller antragstellerin applicant details information \
        personal your ihre eigene meine
        """.split(separator: " ").map(String.init))

    static func namesOther(_ words: [String]) -> Bool { words.contains(where: foreign.contains) }
    static func opensSection(_ words: [String]) -> Bool { words.contains(where: section.contains) }

    /// Known words that together ask for something the profile does not hold: "Contact person phone", "Work address",
    /// "Telefon der Frau", "Anschrift der Firma", "Maiden surname".
    private static func asksElse(_ w: [String], _ key: ContactKey) -> Bool {
        let has = { (list: Set<String>) in w.contains(where: list.contains) }
        if has(["maiden", "geburtsname"]) || has(["contact", "kontakt"]) && w.contains("person") { return true }
        if has(["frau", "mrs", "ms"]), !has(["herr", "mr"]) { return true }
        if key == .company { return has(["address", "adresse", "anschrift", "strasse", "street", "ort", "city", "telefon", "phone", "mail", "email"]) }
        guard key != .jobTitle else { return false }
        if has(["work", "geschaftlich", "dienstlich"]), !has(["home", "privat", "private"]) { return true }
        return has(["firma", "unternehmen", "company", "organisation", "organization", "societe", "empresa", "azienda"])
    }

    static func match(_ label: String) -> ContactKey? {
        let w = words(label)
        guard !w.isEmpty, w.count <= 9, !namesOther(w) else { return nil }
        // "Place of birth", "City of birth", "Geburtsort": not where the user lives.
        if let i = w.firstIndex(of: "birth"), i >= 2, w[i - 1] == "of", ["place", "city", "town", "country"].contains(w[i - 2]) { return nil }
        var best: (weight: Int, at: Int, key: ContactKey, count: Int)?
        for k in keywords where k.words.count <= w.count {
            for i in 0...(w.count - k.words.count) where Array(w[i..<(i + k.words.count)]) == k.words {
                if best == nil || k.weight > best!.weight || (k.weight == best!.weight && i < best!.at) { best = (k.weight, i, k.key, k.words.count) }
            }
        }
        guard let best, !asksElse(w, best.key) else { return nil }
        // A name or today's date only when nothing else is asked: "Middle name", "Date of accident" stay empty.
        if best.key == .fullName || best.key == .today {
            let same = Set(keywords.filter { $0.key == best.key && $0.words.count == 1 }.flatMap(\.words))
            let rest = w[..<best.at] + w[(best.at + best.count)...]
            guard rest.allSatisfy({ same.contains($0) || filler.contains($0) || $0.allSatisfy(\.isNumber) }) else { return nil }
        } else {
            // "IP address", "Ort des Unfalls": a word that is no part of any known label asks for something else ("Vorname(n)" is fine)
            guard w.allSatisfy({ $0.count == 1 || known.contains($0) || $0.allSatisfy(\.isNumber) }) else { return nil }
        }
        return best.key
    }
}
