import Foundation

// MARK: - Working state

public extension Tuner {
    func component(_ role: String) -> TunerComponent? { components.first { $0.role == role } }

}

// MARK: - Evaluation

// MARK: - Project operations

public extension Project {

    /// Reconnect deleted slots only to an unambiguous compatible replacement.
    /// Proposals and targets stay unchanged; Apply remains the only value write.
    mutating func reconnectTuners() {
        for i in tuners.indices {
            var used = Set(tuners[i].components.flatMap(\.componentIDs))
            func replacement(_ reference: String?, quantity: TunerQuantity) -> ComponentID? {
                guard let reference, !reference.isEmpty else { return nil }
                let matches = components.filter { $0.reference == reference }
                guard matches.count == 1, let match = matches.first, !used.contains(match.id),
                      let kind = deviceClass(of: match), TunerQuantity(kind: kind) == quantity else { return nil }
                return match.id
            }
            for j in tuners[i].components.indices {
                var variable = tuners[i].components[j]
                if variable.members.isEmpty {
                    if variable.componentID == nil,
                       let id = replacement(variable.replacementReference, quantity: variable.quantity) {
                        variable.componentID = id
                        variable.replacementReference = nil
                        variable.synced = nil
                        used.insert(id)
                    }
                } else {
                    for k in variable.members.indices where variable.members[k].componentID == nil {
                        if let id = replacement(variable.members[k].replacementReference, quantity: variable.quantity) {
                            variable.members[k].componentID = id
                            variable.members[k].replacementReference = nil
                            variable.members[k].synced = nil
                            used.insert(id)
                        }
                    }
                }
                tuners[i].components[j] = variable
            }
        }
    }

    /// Structural problems only: whether a Tuner is a sound calculation is its
    /// evaluation's business, not the project's.
    func tunerIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        let componentIDs = Set(components.map(\.id))
        for tuner in tuners {
            let id = tuner.id.rawValue
            func invalid(_ message: String) { issues.append(.init(.invalidConstraint, object: id, message: message)) }
            if tuner.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { invalid("A Tuner needs a name") }
            let roles = tuner.components.map(\.role), constantSymbols = tuner.constants.map(\.symbol)
            let declared = [tuner.parameter.symbol] + roles + constantSymbols + tuner.inputs.map(\.symbol)
            for symbol in declared where !TunerExpression.isValidSymbol(symbol) {
                invalid("‘\(symbol)’ is not a valid equation symbol")
            }
            if Set(declared).count != declared.count { invalid("Equation symbols must be unique") }
            do {
                let symbols = try TunerRelation(parsing: tuner.relation).symbols
                if let unknown = symbols.subtracting(declared).sorted().first { invalid("The equation uses undeclared symbol ‘\(unknown)’") }
                if let unused = ([tuner.parameter.symbol] + roles).first(where: { !symbols.contains($0) }) {
                    invalid("The equation does not use ‘\(unused)’")
                }
            } catch { invalid("The equation can’t be read: \(error)") }
            if let expression = tuner.targetExpression {
                do {
                    let symbols = try TunerExpression(parsing: expression).symbols
                    let allowed = Set(constantSymbols + tuner.inputs.map(\.symbol))
                    if !symbols.isSubset(of: allowed) { invalid("Sizing expressions may use only constants and engineering inputs") }
                } catch { invalid("The sizing expression can’t be read: \(error)") }
            }
            for input in tuner.inputs {
                if input.tunerID != nil && input.netID != nil { invalid("An engineering input must have exactly one source") }
            }
            var stressed: Set<String> = []
            for output in tuner.outputs {
                if !TunerExpression.isValidSymbol(output.symbol) || declared.contains(output.symbol) {
                    invalid("Output ‘\(output.symbol)’ needs its own valid equation symbol")
                }
                do {
                    if !(try TunerExpression(parsing: output.expression).symbols).isSubset(of: Set(declared)) {
                        invalid("Output ‘\(output.name)’ uses an undeclared symbol")
                    }
                } catch { invalid("Output ‘\(output.name)’ can’t be read: \(error)") }
                guard let stress = output.stress else { continue }
                guard let role = output.role, let variable = tuner.component(role) else {
                    invalid("Output ‘\(output.name)’ sets a \(stress.title) without a component role"); continue
                }
                if variable.quantity != stress.quantity || output.unit != stress.unit {
                    invalid("Output ‘\(output.name)’ can’t set a \(stress.title) on \(variable.quantity.rawValue) \(role)")
                }
                if !stressed.insert(role + "|" + stress.rawValue).inserted { invalid("Two outputs set \(role)’s \(stress.title)") }
            }
            if let tolerance = tuner.tolerance, !tolerance.isFinite || tolerance < 0 || tolerance > 1 {
                invalid("Accepted nominal deviation must be between 0 and 100%")
            }
            if let solved = tuner.solvedRole, !roles.contains(solved) { invalid("The solved component ‘\(solved)’ is not a role") }
            if tuner.solvedRole == nil && !roles.isEmpty { invalid("A Tuner with components needs a solved component") }
            let linked = tuner.components.flatMap(\.componentIDs)
            if Set(linked).count != linked.count { invalid("A component can fill only one role") }
            for componentID in linked where !componentIDs.contains(componentID) {
                issues.append(.init(.missingReference, object: id, message: "Linked component \(componentID.rawValue) does not exist"))
            }
            func range(_ range: TunerRange?) -> [Double?] { [range?.minimum, range?.maximum] }
            let p = tuner.parameter
            var numbers = tuner.inputs.map(\.value) + [p.target, p.defaultValue] + range(p.recommended) + range(p.allowed) + tuner.constants.map(\.value)
            for c in tuner.components {
                numbers += [c.defaultValue, c.proposed, c.synced] + range(c.recommended) + range(c.allowed)
                numbers += c.members.flatMap { [$0.multiplier, $0.synced] }
                if !c.members.isEmpty && c.componentID != nil { invalid("A variable must use either one component or grouped members") }
                if c.members.contains(where: { !$0.multiplier.isFinite || $0.multiplier <= 0 }) { invalid("Group multipliers must be finite and positive") }
            }
            if numbers.contains(where: { $0.map { !$0.isFinite } ?? false }) { invalid("Tuner values must be finite") }
            let ranges = [p.recommended, p.allowed] + tuner.components.flatMap { [$0.recommended, $0.allowed] }
            if ranges.contains(where: { range in range.map { ($0.minimum ?? -.infinity) > ($0.maximum ?? .infinity) } ?? false }) {
                invalid("A range's minimum must not exceed its maximum")
            }
        }
        return issues
    }
}
