const fs = require('node:fs')
const validator = require('gltf-validator')
const input = fs.readFileSync(process.argv[2])
validator.validateBytes(new Uint8Array(input), {uri: 'RaumScan.glb'}).then(report => {
    console.log(JSON.stringify(report.issues))
    if (report.issues.numErrors || report.issues.numWarnings) process.exitCode = 1
}).catch(error => {
    console.error(error)
    process.exitCode = 2
})
