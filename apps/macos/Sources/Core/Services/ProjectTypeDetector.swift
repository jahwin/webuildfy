import Foundation

enum ProjectTypeDetector {
    static func detect(folderPath: String) -> String? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: folderPath) else { return nil }

        let packageJSON = (folderPath as NSString).appendingPathComponent("package.json")
        if fileManager.fileExists(atPath: packageJSON),
           let data = fileManager.contents(atPath: packageJSON),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = mergedDependencies(json)
            if deps["next"] != nil { return "Next.js" }
            if deps["nuxt"] != nil || deps["nuxt3"] != nil { return "Nuxt" }
            if deps["@remix-run/react"] != nil { return "Remix" }
            if deps["vite"] != nil { return "Vite" }
            if deps["electron"] != nil { return "Electron" }
            if deps["@angular/core"] != nil { return "Angular" }
            if deps["vue"] != nil { return "Vue" }
            if deps["react"] != nil { return "React" }
            if deps["express"] != nil || deps["fastify"] != nil { return "Node.js" }
            return "Node.js"
        }

        let markers: [(String, String)] = [
            ("composer.json", "PHP"),
            ("wp-config.php", "WordPress"),
            ("manage.py", "Django"),
            ("Cargo.toml", "Rust"),
            ("go.mod", "Go"),
            ("requirements.txt", "Python"),
            ("pyproject.toml", "Python"),
            ("Gemfile", "Ruby"),
            ("pom.xml", "Java"),
            ("build.gradle", "Gradle"),
        ]

        for (file, type) in markers {
            if fileManager.fileExists(atPath: (folderPath as NSString).appendingPathComponent(file)) {
                return type
            }
        }

        return nil
    }

    private static func mergedDependencies(_ json: [String: Any]) -> [String: Any] {
        var deps = (json["dependencies"] as? [String: Any]) ?? [:]
        if let dev = json["devDependencies"] as? [String: Any] {
            deps.merge(dev) { current, _ in current }
        }
        return deps
    }
}
