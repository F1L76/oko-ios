import Foundation
import Testing

@testable import OkoCore

struct FieldsTests {
    @Test func prioritiesAndJSON() throws {
        var f = FieldSet()
        f.offer(.STEERING, FieldValue("Левый", .MODEL, 0.7))
        #expect(f.needManual().contains(.STEERING))
        #expect(!f.needManual().contains(.COMMENT))
        f.offer(.STEERING, FieldValue("Левый", .MODEL, 0.95, "salon.jpg"))
        #expect(f.isConfident(.STEERING))
        let accepted = f.offer(.STEERING, FieldValue("Правый", .MODEL, 0.7))
        #expect(!accepted)
        f.setReason(.STEERING, "Проверить")
        #expect(!f.isConfident(.STEERING))
        f.setManual(.MILEAGE, "105100")
        f.offer(.MILEAGE, FieldValue("105053", .OCR, 0.99))
        f.replace(.MILEAGE, FieldValue("105054", .OCR, 1))
        #expect(f[.MILEAGE]?.value == "105100")
        #expect(!f.needManual().contains(.MILEAGE))
        let data = try JSONEncoder().encode(f)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        #expect(json["MILEAGE"]?["manual"] as? Bool == true)
        #expect(json["_reasons"]?["STEERING"] as? String == "Проверить")
        let reloaded = try JSONDecoder().decode(FieldSet.self, from: data)
        #expect(reloaded == f)
    }

    @Test func vin() {
        #expect(VinParser.parse("1HGCM82633A004352")?.checkDigitOk == true)
        #expect(VinParser.parse("1HGCM82634A004352")?.checkDigitOk == false)
        #expect(VinParser.parse("Х TA2I9 17OK 0123456")?.text == "XTA219170K0123456")
        #expect(VinParser.parse("VIN: XTA219170K0123456")?.text == "XTA219170K0123456")
        for bad in [
            "12345678901234567", "AAAAAAAAAAAAAAAAA", "TOYOTA CAMRY 2.5", "A3ENEHBL1N TRADE1N",
            "H0141 768513 KM 5300", "H0141 768513KM 5300",
        ] {
            #expect(VinParser.parse(bad) == nil)
        }
    }

    @Test func odometer() {
        #expect(OdometerParser.parse("ODO 105053 km")?.km == 105053)
        #expect(OdometerParser.parse("13:14\n108 339 km")?.km == 108339)
        #expect(
            OdometerParser.parse(
                "13:14\nTRIP A 760.4\n10.7 L/100km\n20 40 60 80 100 120 140 160 180 200 220 240 260\n183057")?.km
                == 183057)
        #expect(OdometerParser.parse("P R N D\n12°C") == nil)
        #expect(OdometerParser.parse("90 110 70\n180025m")?.km == 180025)
        #expect(OdometerParser.parse("120140\n100\n201124\n40")?.km == 201124)
    }

    @Test func registration() {
        let labels = ["Volkswagen Polo", "Volkswagen Polo GTI", "Kia Rio"]
        let front = """
            CERTIFICAT D’IMMATRICULATION
            A123BC77
            ilaenrnonkaunoHHBi HOMep (VIN)
            XW8ZZZCKZNGO01234
            MapkaoONbKCBArEH NONO
            MoAeAb vOLKSWAGEN POL0
            TnH Te NerkoBOM cegaH
            KaTeropnA TC ABCD, mpinen) gM{
            T'ex BEIRyCKa TC 2021
            Maeea B CnapaKEHHOA c0erOAHRH, KE 1265
            99 95 000000
            """
        let d = StsParser.parse([front], labels)
        #expect(d.plate?.text == "А123ВС77")
        #expect(d.vin == "XW8ZZZCKZNG001234")
        #expect(d.makeModel == "Volkswagen Polo")
        #expect(d.body == "Седан")
        #expect(d.year == 2021)
        #expect(StsParser.parse(["TnH TC | NerkoBOM KOM6N (X3T4bEK)"], labels).body == "Хэтчбек")
        let kombi = StsParser.parse(["TnH TC | NerkoBOM KOMBN"], labels)
        #expect(kombi.body == nil)
        #expect(kombi.bodyText == "комби")
        let wagon = StsParser.parse(["TnH Te | NerkoBOM YHNBEPCAN\nE369TC76", "MoAeAb | KIA RIO"], labels)
        #expect(wagon.body == "Универсал")
        #expect(wagon.makeModel == "Kia Rio")
        #expect(wagon.plate?.text == "Е369ТС76")
        let noise = StsParser.parse(["CERTIFICAT D’IMMATRICULATION\n99 95 000000"], labels)
        #expect(noise.plate == nil && noise.body == nil && noise.makeModel == nil && noise.year == nil)
    }

    @Test func taxi() {
        for sign in ["ТАКСИ", "TAKCN", "taxi 24/7", "Яндекс Go", "YANDEX DRIVE", "ДЕЛИМОБИЛЬ", "Ситидрайв"] {
            #expect(TaxiSigns.detect(sign) != nil)
        }
        for other in ["KIA TRADE-IN ENERGY", "xDrive 30d", "Яндекс Маркет", "А123ВС77"] {
            #expect(TaxiSigns.detect(other) == nil)
        }
    }

    @Test func vote() {
        let a = Label(label: "Kia Rio", conf: 0.8)
        let b = Label(label: "Hyundai Solaris", conf: 0.9)
        let weak = Label(label: "Москвич 412", conf: 0.09)
        let vote = MakeModelVote.pick([a, b, Label(label: a.label, conf: 0.6), weak])
        #expect(vote?.label == a.label)
        #expect(vote?.photos == [0, 2])
        #expect(vote?.conf == 0.8)
        #expect(vote?.total == 4 && vote?.reliable == 3)
        #expect(MakeModelVote.pick([a, b])?.label == b.label)
        #expect(MakeModelVote.pick([weak, nil]) == nil)
    }

    @Test func cabinPhoto() {
        let catalog = Label(label: "АКПП", conf: 0.97)
        let strong = FieldRules.decide(
            .TRANSMISSION, photo: Label(label: "МКПП", conf: 0.99), catalog: catalog, model: "Kia Rio", vin: nil)
        #expect(strong.value == "МКПП" && strong.source == .MODEL && strong.why == nil)
        let weak = FieldRules.decide(
            .TRANSMISSION, photo: Label(label: "МКПП", conf: 0.8), catalog: catalog, model: "Kia Rio", vin: nil)
        #expect(weak.value == "АКПП" && weak.source == .CATALOG && weak.why != nil)
        let conflict = FieldRules.decide(
            .STEERING, photo: Label(label: "Правый", conf: 0.98), catalog: nil, model: nil,
            vin: "XTA219170K0123456")
        #expect(conflict.source == .MODEL && conflict.why != nil)
    }

    @Test func autofill() {
        var fields = FieldSet()
        let catalog = Catalog(data: [
            "Kia Rio": [
                "transmission": ["ROBOT": 8, "VARIATOR": 12], "engine_type": ["GASOLINE": 18, "DIESEL": 2],
                "drive": ["FORWARD_CONTROL": 20], "body_type": ["WAGON": 20],
            ]
        ])
        let steps = [
            "STS": Evidence(file: "sts.jpg", raw: "KIA RIO\nА123ВС77\nЛЕГКОВОЙ СЕДАН\nXTA219170K0123456"),
            "VIN": Evidence(file: "vin.jpg", text: "XTA219170K0123456"),
            "ENGINE_VIDEO": Evidence(file: "motor.mov"),
        ]
        let sound = EngineSound.Result(running: true, lines: [103, 154], strongestDb: 21, lowMinusMidDb: 15)
        Autofill.run(
            &fields, steps: steps, sound: sound, damages: ["tire flat"], location: "55.7, 37.6",
            planVin: "XTA219170K0123457", catalog: catalog, labels: ["Kia Rio"])
        #expect(fields[.TRANSMISSION]?.value == "АКПП")
        #expect(fields[.BODY_TYPE]?.value == "Седан")
        #expect(fields[.ENGINE_TYPE]?.value == "Бензин")
        #expect(fields[.STEERING]?.value == "Левый")
        #expect(fields[.DRIVE]?.value == "Передний")
        #expect(fields[.VIN_MATCH]?.value == "Да")
        #expect(fields[.OPERABLE]?.source == .SOUND)
        #expect(fields[.TECH_STATE]?.value == "Непригодное")
        #expect(fields[.LOCATION]?.source == .DEVICE)
        #expect(fields.reason(.VIN) != nil)
        #expect(!fields.isConfident(.PLATE))
        fields.setManual(.OPERABLE, "Не проверена")
        fields.techState([])
        #expect(fields[.TECH_STATE] == nil)
    }

    @Test func engineSpectrum() {
        let rate = 44100
        var samples = [Float](repeating: 0, count: rate * 5)
        #expect(EngineSound.analyze(Array(samples.prefix(rate)), rate) == nil)
        var seed: UInt64 = 7
        for i in samples.indices {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            samples[i] = (Float(seed >> 32) / Float(UInt32.max) - 0.5) * 0.008
        }
        #expect(EngineSound.analyze(samples, rate)?.running == false)
        for i in samples.indices {
            let phase = 2 * Double.pi * Double(i) / Double(rate)
            samples[i] += Float(0.003 * sin(100 * phase))
        }
        #expect(EngineSound.analyze(samples, rate)?.running == false)
        for i in samples.indices {
            let phase = 2 * Double.pi * 26.7 * Double(i) / Double(rate)
            for k in 1...7 { samples[i] += Float(sin(Double(k) * phase) * 0.01 / Double(k)) }
        }
        #expect(EngineSound.analyze(samples, rate)?.running == true)
    }
}
