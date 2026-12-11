//
//  CustomStyleSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 11/12/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import RealmSwift
import Nimble
import Quick

final class CustomStyleSpec: QuickSpec {
    override class func spec() {
        func parse(_ xml: String, filename: String? = nil) -> Style? {
            let parser = XMLParser(data: xml.data(using: .utf8)!)
            let delegate = StyleParserDelegate(filename: filename)
            parser.delegate = delegate
            guard parser.parse() else { return nil }
            return delegate.style
        }

        func csl(id: String, title: String = "My Style", info: String = "", body: String = "<citation><layout/></citation>") -> String {
            return """
            <?xml version="1.0" encoding="utf-8"?>
            <style xmlns="http://purl.org/net/xbiblio/csl" class="in-text" version="1.0">
              <info>
                <title>\(title)</title>
                <id>\(id)</id>
                \(info)
              </info>
              \(body)
            </style>
            """
        }

        describe("style identifier") {
            it("recognizes Zotero repository identifiers") {
                expect(Style.isRepositoryIdentifier("http://www.zotero.org/styles/apa")).to(beTrue())
                expect(Style.isRepositoryIdentifier("https://www.zotero.org/styles/apa")).to(beTrue())
                expect(Style.isRepositoryIdentifier("http://example.com/styles/apa")).to(beFalse())
                expect(Style.isRepositoryIdentifier("my-style")).to(beFalse())
            }

            it("matches http and https repository identifiers") {
                expect(Style.identifiersMatch("https://www.zotero.org/styles/apa", "http://www.zotero.org/styles/apa")).to(beTrue())
                expect(Style.identifiersMatch("http://www.zotero.org/styles/apa", "https://www.zotero.org/styles/apa")).to(beTrue())
                expect(Style.identifiersMatch("http://www.zotero.org/styles/apa", "http://www.zotero.org/styles/apa-modified")).to(beFalse())
                expect(Style.identifiersMatch("https://example.com/style", "http://example.com/style")).to(beFalse())
            }

            it("uses repository identifier for remote styles") {
                let json = """
                {"title":"APA","name":"apa","dependent":0,"categories":{"format":"author-date","fields":["psychology"]},"updated":"2024-01-01 00:00:00","href":"https://www.zotero.org/styles/apa"}
                """
                let style = try? JSONDecoder().decode(RemoteStyle.self, from: json.data(using: .utf8)!)
                expect(style?.id).to(equal("http://www.zotero.org/styles/apa"))
            }

            it("accepts redirected repository parents") {
                expect(Style.isAcceptedParent(identifier: "http://www.zotero.org/styles/harvard-cite-them-right", for: "http://www.zotero.org/styles/harvard1")).to(beTrue())
                expect(Style.isAcceptedParent(identifier: "http://www.zotero.org/styles/apa", for: "https://www.zotero.org/styles/apa")).to(beTrue())
                expect(Style.isAcceptedParent(identifier: "https://example.com/parent", for: "https://example.com/parent")).to(beTrue())
                expect(Style.isAcceptedParent(identifier: "https://example.com/other", for: "https://example.com/parent")).to(beFalse())
                expect(Style.isAcceptedParent(identifier: "https://example.com/parent", for: "http://www.zotero.org/styles/apa")).to(beFalse())
                expect(Style.isAcceptedParent(identifier: "http://www.zotero.org/styles/apa", for: "https://example.com/parent")).to(beFalse())
            }

            it("downloads only over https") {
                expect(Style.downloadUrl(for: "http://www.zotero.org/styles/apa")?.absoluteString).to(equal("https://www.zotero.org/styles/apa"))
                expect(Style.downloadUrl(for: "https://example.com/style.csl")?.absoluteString).to(equal("https://example.com/style.csl"))
                expect(Style.downloadUrl(for: "http://example.com/style.csl")).to(beNil())
                expect(Style.downloadUrl(for: "my-style")).to(beNil())
            }
        }

        describe("style parser") {
            it("doesn't mark parsed styles as custom") {
                expect(parse(csl(id: "http://example.com/my-style"))?.isCustom).to(beFalse())
            }

            it("falls back to identifier when self link and updated date are missing") {
                let style = parse(csl(id: "http://example.com/my-style"), filename: "custom-1")
                expect(style?.identifier).to(equal("http://example.com/my-style"))
                expect(style?.href.absoluteString).to(equal("http://example.com/my-style"))
                expect(style?.updated).to(equal(Date(timeIntervalSince1970: 0)))
                expect(style?.filename).to(equal("custom-1"))
            }

            it("prefers self link and updated date when available") {
                let info = """
                <link href="http://example.com/self" rel="self"/>
                <updated>2024-01-02T03:04:05+00:00</updated>
                """
                let style = parse(csl(id: "my-style", info: info))
                expect(style?.href.absoluteString).to(equal("http://example.com/self"))
                expect(style?.updated).to(equal(Formatter.iso8601.date(from: "2024-01-02T03:04:05+00:00")))
            }

            it("rejects styles without title or citation") {
                expect(parse(csl(id: "my-style", title: ""))).to(beNil())
                expect(parse(csl(id: "my-style", body: "<bibliography><layout/></bibliography>"))).to(beNil())
                expect(parse("not xml")).to(beNil())
            }

            it("reads parent of dependent style") {
                let info = """
                <link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>
                """
                let style = parse(csl(id: "my-dependent", info: info, body: ""))
                expect(style?.dependencyId).to(equal("http://www.zotero.org/styles/apa"))
            }

            it("reads source link as parent, first link wins") {
                let info = """
                <link href="http://www.zotero.org/styles/nature" rel="source"/>
                <link href="http://www.zotero.org/styles/apa" rel="independent-parent"/>
                """
                let style = parse(csl(id: "my-dependent", info: info, body: ""))
                expect(style?.dependencyId).to(equal("http://www.zotero.org/styles/nature"))
            }
        }

        describe("style database requests") {
            var realm: Realm!

            beforeEach {
                var config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
                config.objectTypes = [RStyle.self]
                realm = try! Realm(configuration: config)
            }

            func style(id: String, title: String = "Repo", filename: String = "repo", dependencyId: String? = nil, updated: Date = Date(), isCustom: Bool = false) -> Style {
                return Style(
                    identifier: id,
                    dependencyId: dependencyId,
                    title: title,
                    updated: updated,
                    href: URL(string: id)!,
                    filename: filename,
                    supportsBibliography: true,
                    isNoteStyle: false,
                    defaultLocale: nil,
                    isCustom: isCustom
                )
            }

            func addRStyle(id: String, title: String, filename: String, installed: Bool = true, isCustom: Bool = false) {
                try! realm.write {
                    let rStyle = RStyle()
                    rStyle.identifier = id
                    rStyle.title = title
                    rStyle.href = id
                    rStyle.filename = filename
                    rStyle.updated = Date(timeIntervalSince1970: 0)
                    rStyle.installed = installed
                    rStyle.isCustom = isCustom
                    realm.add(rStyle)
                }
            }

            func store(_ style: Style, dependency: Style?) -> [String] {
                var unused: [String] = []
                try! realm.write {
                    unused = try StoreStyleDbRequest(style: style, dependency: dependency).process(in: realm)
                }
                return unused
            }

            it("doesn't overwrite custom styles with bundled styles") {
                addRStyle(id: "http://www.zotero.org/styles/apa-modified", title: "Custom", filename: "custom-1", isCustom: true)

                var updated: [String] = []
                try! realm.write {
                    updated = try SyncStylesDbRequest(styles: [style(id: "http://www.zotero.org/styles/apa-modified")]).process(in: realm)
                }

                let rStyle = realm.object(ofType: RStyle.self, forPrimaryKey: "http://www.zotero.org/styles/apa-modified")
                expect(updated).to(beEmpty())
                expect(rStyle?.title).to(equal("Custom"))
                expect(rStyle?.filename).to(equal("custom-1"))
                expect(rStyle?.isCustom).to(beTrue())
            }

            it("updates repository styles") {
                addRStyle(id: "http://www.zotero.org/styles/apa", title: "Old", filename: "apa")

                try! realm.write {
                    _ = try SyncStylesDbRequest(styles: [style(id: "http://www.zotero.org/styles/apa")]).process(in: realm)
                }

                expect(realm.object(ofType: RStyle.self, forPrimaryKey: "http://www.zotero.org/styles/apa")?.title).to(equal("Repo"))
            }

            it("doesn't install custom style as repository style") {
                addRStyle(id: "http://www.zotero.org/styles/apa-modified", title: "Custom", filename: "custom-1", isCustom: true)

                var thrownError: Error?
                do {
                    try realm.write {
                        _ = try InstallStyleDbRequest(identifier: "http://www.zotero.org/styles/apa-modified").process(in: realm)
                    }
                } catch let error {
                    thrownError = error
                }

                guard let error = thrownError as? InstallStyleDbRequest.Error, case .customStyleExists(let title) = error else {
                    fail("expected customStyleExists error, got \(String(describing: thrownError))")
                    return
                }
                expect(title).to(equal("Custom"))
            }

            it("stores custom style flag") {
                _ = store(style(id: "http://example.com/custom", filename: "custom-1", isCustom: true), dependency: nil)
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: "http://example.com/custom")?.isCustom).to(beTrue())
            }

            it("removes previous file of re-imported style") {
                _ = store(style(id: "http://example.com/custom", filename: "custom-1", isCustom: true), dependency: nil)
                let unused = store(style(id: "http://example.com/custom", filename: "custom-2", isCustom: true), dependency: nil)

                expect(unused).to(equal(["custom-1"]))
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: "http://example.com/custom")?.filename).to(equal("custom-2"))
            }

            it("clears parent of style re-imported as independent and removes the unused parent") {
                let parent = style(id: "https://example.com/parent", filename: "custom-parent", isCustom: true)
                _ = store(style(id: "http://example.com/custom", filename: "custom-1", dependencyId: parent.identifier, isCustom: true), dependency: parent)
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: parent.identifier)?.installed).to(beFalse())

                let unused = store(style(id: "http://example.com/custom", filename: "custom-2", isCustom: true), dependency: nil)

                expect(realm.object(ofType: RStyle.self, forPrimaryKey: "http://example.com/custom")?.dependency).to(beNil())
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: parent.identifier)).to(beNil())
                expect(Set(unused)).to(equal(["custom-1", "custom-parent"]))
            }

            it("replaces parent of re-imported style") {
                let parent = style(id: "https://example.com/parent", filename: "custom-parent", isCustom: true)
                let newParent = style(id: "https://example.com/new-parent", filename: "custom-new-parent", isCustom: true)
                _ = store(style(id: "http://example.com/custom", filename: "custom-1", dependencyId: parent.identifier, isCustom: true), dependency: parent)

                let unused = store(style(id: "http://example.com/custom", filename: "custom-2", dependencyId: newParent.identifier, isCustom: true), dependency: newParent)

                expect(realm.object(ofType: RStyle.self, forPrimaryKey: "http://example.com/custom")?.dependency?.identifier).to(equal(newParent.identifier))
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: parent.identifier)).to(beNil())
                expect(Set(unused)).to(equal(["custom-1", "custom-parent"]))
            }

            it("keeps previous parent which is installed or used by other styles") {
                addRStyle(id: "http://www.zotero.org/styles/apa", title: "APA", filename: "apa")
                let installedParent = Style(rStyle: realm.object(ofType: RStyle.self, forPrimaryKey: "http://www.zotero.org/styles/apa")!)!
                let sharedParent = style(id: "https://example.com/parent", filename: "custom-parent", isCustom: true)
                _ = store(style(id: "http://example.com/a", filename: "custom-a", dependencyId: installedParent.identifier, isCustom: true), dependency: installedParent)
                _ = store(style(id: "http://example.com/b", filename: "custom-b", dependencyId: sharedParent.identifier, isCustom: true), dependency: sharedParent)
                _ = store(style(id: "http://example.com/c", filename: "custom-c", dependencyId: sharedParent.identifier, isCustom: true), dependency: sharedParent)

                let unusedA = store(style(id: "http://example.com/a", filename: "custom-a", isCustom: true), dependency: nil)
                let unusedB = store(style(id: "http://example.com/b", filename: "custom-b", isCustom: true), dependency: nil)

                expect(unusedA).to(beEmpty())
                expect(unusedB).to(beEmpty())
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: installedParent.identifier)).toNot(beNil())
                expect(realm.object(ofType: RStyle.self, forPrimaryKey: sharedParent.identifier)?.dependent.count).to(equal(1))
            }
        }
    }
}
