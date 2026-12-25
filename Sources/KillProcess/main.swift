import Foundation

await ProcessList.run(
    on: Tinycast(input: .standardInput, output: .standardOutput), sample: RunningProcess.all)
