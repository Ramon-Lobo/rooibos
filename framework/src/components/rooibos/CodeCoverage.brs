function init()
    ' Lean task: neither this node nor the task thread loads the coverage model
    ' (components/rooibos/CodeCoverage.json). A real app's model is a few MB of JSON but
    ' costs about a gigabyte of interpreter heap per copy, and one copy used to live in
    ' the app isolate (init) and a second in this task's isolate. The task only tallies
    ' hits by integer index; the main thread joins the tallies to the model in
    ' rooibos.Coverage.rebuildModel.
    m.port = createObject("roMessagePort")
    m.top.observeFieldScoped("entry", m.port)
    ' save arrives on the same port so the task thread can block on wait() instead of
    ' polling m.top.save (a cross-thread rendezvous) on a sleep loop
    m.top.observeFieldScoped("save", m.port)
    m.top.functionName = "runTaskThread"
    m.top.control = "RUN"
end function

function runTaskThread() as void
    ' Integer-indexed tallies, grown on demand, with no model behind them:
    '   m.lineHits[fileIndex][lineNumber]      = hits
    '   m.fnHits[fileIndex][functionIndex]     = hits
    '   m.brHits[fileIndex][blockId][branchId] = hits
    ' Line numbers are the instrumented lines' own numbers (not indexes into file.lines);
    ' rebuildModel maps them to model indexes on the main thread.
    m.lineHits = []
    m.fnHits = []
    m.brHits = []
    ' Entries whose ids are negative or malformed are skipped and tallied. Ids that are
    ' well-formed but absent from the model (a package mixing instrumentation passes) can
    ' only be told apart against the model, so rebuildModel counts those and prints the
    ' warning.
    m.unmatchedEntries = 0
    while true
        events = []
        saving = false
        ' blocking wait: zero CPU and no cross-thread field reads while idle
        message = wait(0, m.port)
        if message.getField() = "save" then
            saving = (message.getData() = true)
        else
            events.push(message)
        end if
        if saving = true then
            ? "Saving unprocessed code cov events..."
            'Drain all the unprocessed messages (3ms grace per message, then done)
            while true
                message = wait(3, m.port)
                if message = invalid then
                    exit while
                else if message.getField() <> "save" then
                    events.push(message)
                end if
            end while

            ? "Found" events.count() " unprocessed events..."
        end if

        ' entry.r values below are force-substituted at build time from the TS
        ' CodeCoverageLineType enum (FileFactory.createCoverageComponent keys on the
        ' #LINE_TYPE_*# markers), so producer and consumer cannot drift. The literals
        ' here only matter for parsing this template standalone.

        for each event in events
            entry = event.getData()
            if entry <> invalid then
                f = entry.f
                if f = invalid or f < 0 then
                    m.unmatchedEntries++
                else if entry.r = 4 then ' #LINE_TYPE_FUNCTION#
                    fn = entry.fn
                    if fn <> invalid and fn >= 0 then
                        counts = m.fnHits[f]
                        if counts = invalid then
                            counts = []
                            m.fnHits[f] = counts
                        end if
                        c = counts[fn]
                        if c = invalid then counts[fn] = 1 else counts[fn] = c + 1
                    else
                        m.unmatchedEntries++
                    end if
                else if entry.r = 3 then ' #LINE_TYPE_BRANCH#
                    ' block and branch ids are assigned as array indexes at build time
                    bl = entry.bl
                    br = entry.br
                    if bl <> invalid and bl >= 0 and br <> invalid and br >= 0 then
                        blocks = m.brHits[f]
                        if blocks = invalid then
                            blocks = []
                            m.brHits[f] = blocks
                        end if
                        arms = blocks[bl]
                        if arms = invalid then
                            arms = []
                            blocks[bl] = arms
                        end if
                        c = arms[br]
                        if c = invalid then arms[br] = 1 else arms[br] = c + 1
                    else
                        m.unmatchedEntries++
                    end if
                else if entry.r = 1 then ' #LINE_TYPE_CODE#
                    l = entry.l
                    if l <> invalid and l >= 0 then
                        counts = m.lineHits[f]
                        if counts = invalid then
                            counts = []
                            m.lineHits[f] = counts
                        end if
                        c = counts[l]
                        if c = invalid then counts[l] = 1 else counts[l] = c + 1
                    else
                        m.unmatchedEntries++
                    end if
                end if
            end if
        end for

        if saving = true then
            m.top.coverageResults = publishHits()
            return
        end if
    end while

end function

' Condenses the tallies to the sparse hit counts and hands those across threads instead of
' the whole model. A task-thread field set blocks until the render thread has deserialized
' the value, with a fixed engine timeout, and the full model of a large app (every file
' with all lines, functions and branches) can exceed it. The hits go through a file when
' tmp:/ is writable, so the field set itself stays tiny; if the write fails they travel
' inline in the field, which is still far smaller than the model.
'
' One entry per file with hits, in file index order:
'   { i: file index, ln: { "<line number>": hits }, f: { "<function index>": hits },
'     b: { "<block id>": [hits per branch id] } }
' "ln" is keyed by line NUMBER (the task has no model to map it to an index in file.lines);
' the other counts are keyed by index into CodeCoverage.json. rebuildModel (main thread)
' applies them. The handover also carries the task's own unmatched-entry count.
function publishHits() as object
    hits = []
    n = m.lineHits.count()
    if m.fnHits.count() > n then n = m.fnHits.count()
    if m.brHits.count() > n then n = m.brHits.count()
    for fileIndex = 0 to n - 1
        lineHits = {}
        counts = m.lineHits[fileIndex]
        if counts <> invalid then
            for i = 0 to counts.count() - 1
                if counts[i] <> invalid then lineHits[stri(i).trim()] = counts[i]
            end for
        end if
        functionHits = {}
        counts = m.fnHits[fileIndex]
        if counts <> invalid then
            for i = 0 to counts.count() - 1
                if counts[i] <> invalid then functionHits[stri(i).trim()] = counts[i]
            end for
        end if
        branchHits = {}
        blocks = m.brHits[fileIndex]
        if blocks <> invalid then
            for bl = 0 to blocks.count() - 1
                arms = blocks[bl]
                if arms <> invalid then
                    armHits = []
                    for br = 0 to arms.count() - 1
                        if arms[br] <> invalid then armHits.push(arms[br]) else armHits.push(0)
                    end for
                    branchHits[stri(bl).trim()] = armHits
                end if
            end for
        end if
        if lineHits.count() > 0 or functionHits.count() > 0 or branchHits.count() > 0 then
            hits.push({ "i": fileIndex, "ln": lineHits, "f": functionHits, "b": branchHits })
        end if
    end for

    path = "tmp:/rooibos-coverage-hits.json"
    if WriteAsciiFile(path, FormatJson(hits)) then
        return { "hitsFile": path, "unmatched": m.unmatchedEntries }
    end if
    return { "hits": hits, "unmatched": m.unmatchedEntries }
end function
