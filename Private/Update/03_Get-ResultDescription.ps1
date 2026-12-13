function Get-ResultDescription ($val) {
    switch ($val) {
        0 { 'Not Started' }
        1 { 'In Progress' }
        2 { 'Succeeded' }
        3 { 'Succeeded With Errors' }
        4 { 'Failed' }
        5 { 'Aborted' }
        default { "Unknown ($val)" }
    }
}
