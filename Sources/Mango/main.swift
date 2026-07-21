// Mango — thin executable launcher.
// Everything real lives in the MangoKit library so it can be unit-tested,
// self-tested and snapshot-rendered. Do not add logic to this file.
import MangoKit

await MangoLauncher.run(arguments: CommandLine.arguments)
