//=============================================================================
//  Masterpiece registration - a MuseScore 4 plugin (version 0.9.2)
//
//  Writes the registration (which organ stops are on) of a Masterpiece Organ
//  into a MuseScore score, as keyswitch notes on a registration staff, so that
//  MuseScore can play an organ through Masterpiece with changing registrations.
//
//  Masterpiece Organ (https://masterpieceorgan.com/, source code at
//  https://github.com/bonninr/masterpiece) is a sample-based pipe organ
//  instrument that plays GrandOrgue, Hauptwerk and jOrgan organs. This plugin is
//  an independent tool for it and is not part of Masterpiece Organ itself.
//
//  Copyright (c) 2026 Diego Denolf (graffesmusic)
//  Developed with the help of Claude (Anthropic).
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//=============================================================================
//
//  HOW IT WORKS
//    Masterpiece can be switched with MIDI notes: every stop (and coupler,
//    tremulant, ...) has an ON note, and one shared note switches everything
//    off. The mapping is stored in the organ's MIDI map (.mpmidi). A
//    registration is written as ONE chord on a staff that plays on the MIDI
//    channel of the map (16): the shared cancel note plus the ON note of every
//    stop that is on. Masterpiece receives the cancel note first, so the chord
//    is always a complete registration.
//
//  WHAT THE PLUGIN DOES
//    * keeps a list of your organs (name, MIDI map, organ definition)
//    * shows the stops grouped by division, as a panel or a list
//    * inserts the registration at the selected rest, replaces an existing one,
//      and reads an existing one back into the panel ("Read at cursor")
//    * lists all registrations of the score with their measure ("Report...")
//    It does not create or change the registration staff (use a custom
//    instrument or a template for that), and it does not read or write
//    anything else of the score.
//
//  ORGAN FORMATS (the organ definition, as installed by Masterpiece)
//    * Hauptwerk, compact form      ~/.config/Masterpiece/Packaged/<id>/OrganDefinitions/
//    * GrandOrgue                   the .organ file
//    * jOrgan                       the organ.xml that Masterpiece makes from the
//                                   .disposition (the .disposition itself is not read)
//    Nothing is hard-coded about a particular organ: control IDs, stop names,
//    note numbers and divisions all come from the two files.
//
//  INSTALL
//    Copy this file and masterpiece-registration.png (the picture shown in the
//    plugin list) to <Documents>/MuseScore4/Plugins/ and enable it in
//    Home > Plugins (restart MuseScore). The organ list and your settings are
//    kept in masterpiece-registration.json next to this file (plain JSON).
//=============================================================================

import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import MuseScore 3.0
import FileIO 3.0

MuseScore {
    version: "0.9.2"
    title: "Masterpiece registration"
    description: "Lists the stops of a Masterpiece organ and inserts a registration (keyswitch chord) into the score"
    categoryCode: "composing-arranging-tools"
    thumbnailName: "masterpiece-registration.png"
    requiresScore: false
    pluginType: "dialog"
    width: 1180
    height: 720

    FileIO { id: cfg }
    FileIO { id: fMidi }
    FileIO { id: fOrgan }

    ListModel { id: stopModel }

    // Cancel (all-off) note found in the MIDI map, -1 when there is none.
    property int cancelNote: -1
    // Note values offered for the registration chord: [numerator, denominator]
    property var durations: [[1, 4], [1, 8], [1, 16], [1, 32]]

    // Panel view: [{ name, idx: [row numbers in stopModel] }], console order.
    property var panelGroups: []
    // Bumped whenever a tick changes, so the panel buttons re-read stopModel.
    property int tickRev: 0

    property string monoFont: Qt.platform.os === "windows" ? "Consolas" : "monospace"

    // ========================================================================
    //  PARSER  (plain JavaScript, no QML types; tested outside MuseScore)
    // ========================================================================
    // BEGIN PARSER

    // MIDI note number -> name, with the convention MuseScore and midisnoop
    // use: 0 = C-1, 60 = C4.
    function noteName(n) {
        var names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
        return names[n % 12] + (Math.floor(n / 12) - 1);
    }

    // Reads the lines of a .mpmidi file such as
    //   note 16 2 switch 10086 0 0 on 0 127 JACK_MIDI
    // and returns [{channel, note, controlId, state: "on"|"off"}].
    function parseMidiMap(text) {
        var rows = [];
        var lines = text.split(/\r?\n/);
        var re = /^\s*note\s+(\d+)\s+(\d+)\s+switch\s+(\d+)\s+\S+\s+\S+\s+(on|off)\b/i;
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i];
            if (line.length === 0 || line.charAt(0) === "#")
                continue;
            var m = re.exec(line);
            if (m)
                rows.push({ channel: parseInt(m[1]), note: parseInt(m[2]),
                            controlId: m[3], state: m[4].toLowerCase() });
        }
        return rows;
    }

    // The compact Hauptwerk form has names like "Subbass16" or "Rauschwerk5f":
    // put a space between the name and the number ("Subbass 16").
    function prettyStopName(n) {
        return xmlText(n).replace(/([A-Za-z\u00c0-\u024f])(\d)/, "$1 $2");
    }

    // One pass over the organ definition (one <o>...</o> object per line).
    // controlSet: { "<controlId>": true, ... } of the IDs we care about.
    //
    //   stops        { "<stopId>": "Holzgedeckt 8'" }   from "<id>_<name>" objects
    //   links        [[a, b], ...]  link objects <o><a>A</a><b>B</b><h>..</h></o>
    //                that involve one of our control IDs
    //   controlNames { "<controlId>": "CustPg1_Stop 2101" }
    function parseOrgan(text, controlSet) {
        var stops = {};
        var links = [];
        var controlNames = {};
        var switchNames = {};      // "<id>": plain name, from the Switch list only
        var stopDiv = {};          // "<stopId>": "<divisionId>"   (<c> of a Stop object)
        var stopOrder = {};        // "<stopId>": position number  (<f> of a Stop object)
        var divNames = {};         // "<divisionId>": "Great"      (Division list)
        var keyActions = [];       // couplers: { src, dst, sw } (keyboard ids, switch id)
        var swLinks = [];          // all links of the SwitchLinkage list
        var curType = "";          // ObjectType of the list we are in
        var lines = text.split("\n");
        var linkRe = /^<b>(\d+)<\/b><h>[^<]*<\/h><\/o>\s*$/;
        var stopRe = /<b>(\d+)_([^<]+)<\/b>/;
        var nameRe = /<b>([^<]*)<\/b>/;

        for (var i = 0; i < lines.length; i++) {
            var line = lines[i];
            if (line.indexOf("<o><a>") !== 0) {
                var hdr = /<ObjectList ObjectType="([^"]*)"/.exec(line);
                if (hdr) curType = hdr[1];
                continue;
            }
            var e = line.indexOf("</a>");
            if (e < 0)
                continue;
            var id = line.substring(6, e);
            var rest = line.substring(e + 4);

            // link object: <o><a>10086</a><b>2101</b><h>N</h></o>
            if (rest.indexOf("<b>") === 0) {
                var l = linkRe.exec(rest);
                if (l) {
                    if (controlSet[id] || controlSet[l[1]])
                        links.push([id, l[1]]);
                    if (curType === "SwitchLinkage")
                        swLinks.push([id, l[1]]);
                    continue;
                }
            }

            // key actions: <o><a>srcKeyboard</a><d>dstKeyboard</d><f>switch</f>...
            // (only the coupler ones have a switch)
            if (curType === "KeyAction") {
                var kd = /<d>(\d+)<\/d>/.exec(rest);
                var kf = /<f>(\d+)<\/f>/.exec(rest);
                if (kd && kf)
                    keyActions.push({ src: id, dst: kd[1], sw: kf[1] });
                continue;
            }

            // stop object: name is "<same id>_<stop name>"
            var s = stopRe.exec(rest);
            if (s && s[1] === id) {
                if (!(id in stops))
                    stops[id] = prettyStopName(s[2]);
                // division and order come from the Stop list, whatever other
                // list used the same "<id>_<name>" first
                if (curType === "Stop") {
                    var dv = /<c>(\d+)<\/c>/.exec(rest);
                    var od = /<f>(\d+)<\/f>/.exec(rest);
                    if (dv) stopDiv[id] = dv[1];
                    if (od) stopOrder[id] = parseInt(od[1]);
                }
                continue;
            }

            // division names: <o><a>2</a><b>Great</b>...
            if (curType === "Division") {
                var dn = nameRe.exec(rest);
                if (dn && !(id in divNames))
                    divNames[id] = dn[1];
                continue;
            }

            // plain switch objects: couplers, tremulants, ... (IDs are only
            // unique per list, so only the Switch list is used)
            if (curType === "Switch") {
                var sw = nameRe.exec(rest);
                if (sw && !/^\d+$/.test(sw[1]) && !(id in switchNames))
                    switchNames[id] = sw[1];
            }

            // the control object itself (only to have a name as a fallback)
            if (controlSet[id]) {
                var c = nameRe.exec(rest);
                if (c && !/^\d+$/.test(c[1]) && !(id in controlNames))
                    controlNames[id] = c[1];
            }
        }
        return { stops: stops, links: links, controlNames: controlNames,
                 switchNames: switchNames, stopDiv: stopDiv, stopOrder: stopOrder,
                 divNames: divNames, keyActions: keyActions, swLinks: swLinks };
    }

    // Combines the keyswitch map with the organ definition.
    // true when the letters of abbr appear in order in name (same first
    // letter, case-insensitive): "OW" fits "Oberwerk", "BW" fits "Brustwerk"
    function isSubsequence(abbr, name) {
        var a = abbr.toLowerCase();
        var n = name.toLowerCase();
        if (!a.length || a.charAt(0) !== n.charAt(0)) return false;
        var j = 0;
        for (var i = 0; i < n.length && j < a.length; i++)
            if (n.charAt(i) === a.charAt(j)) j++;
        return j === a.length;
    }

    // Returns { entries: [...], cancels: [{channel, note, count}] }
    function buildStops(rows, organ) {
        var byControl = {};
        var order = [];
        for (var i = 0; i < rows.length; i++) {
            var r = rows[i];
            if (!(r.controlId in byControl)) {
                byControl[r.controlId] = { controlId: r.controlId, channel: r.channel,
                                           on: -1, off: -1 };
                order.push(r.controlId);
            }
            var b = byControl[r.controlId];
            if (r.state === "on")  { b.on = r.note;  b.channel = r.channel; }
            if (r.state === "off") { b.off = r.note; if (b.on < 0) b.channel = r.channel; }
        }

        var entries = [];
        var offCount = {};
        for (var k = 0; k < order.length; k++) {
            var c = byControl[order[k]];
            var stopId = "";
            var via = "";

            // 0. the control IS a stop (a map that targets the stop switches
            //    themselves: "switch 2001" for the stop with ID 2001)
            if (organ.stops[c.controlId]) { stopId = c.controlId; via = "direct"; }

            // 1. link object from the control to a stop (either direction)
            for (var j = 0; j < organ.links.length && !stopId; j++) {
                var a = organ.links[j][0], bb = organ.links[j][1];
                if (a === c.controlId && organ.stops[bb]) { stopId = bb; via = "link"; }
            }
            for (var j2 = 0; j2 < organ.links.length && !stopId; j2++) {
                var a2 = organ.links[j2][0], b2 = organ.links[j2][1];
                if (b2 === c.controlId && organ.stops[a2]) { stopId = a2; via = "link"; }
            }

            // 2. fallback: control name ends in the stop ID ("CustPg1_Stop 2101")
            if (!stopId) {
                var nm = organ.controlNames[c.controlId];
                var t = nm ? /(\d+)\s*$/.exec(nm) : null;
                if (t && organ.stops[t[1]]) { stopId = t[1]; via = "name"; }
            }

            // 3. not a stop: a linked Switch object with a plain name
            //    (coupler, tremulant, ...), e.g. "HW/P" or "Tremulant OW"
            var label = "";
            var target = "";
            if (!stopId) {
                // the control itself is a plain named switch ("switch 1006" = "HW/P")
                var own = organ.switchNames ? organ.switchNames[c.controlId] : "";
                if (own && !/^CustPg\d+_/.test(own)) {
                    label = own.replace(/[\s.]+$/, "");
                    target = c.controlId;
                }
                for (var j3 = 0; j3 < organ.links.length && !label; j3++) {
                    var l3 = organ.links[j3];
                    var other = l3[0] === c.controlId ? l3[1]
                              : (l3[1] === c.controlId ? l3[0] : "");
                    if (other && organ.switchNames && organ.switchNames[other]) {
                        label = organ.switchNames[other].replace(/[\s.]+$/, "");
                        target = other;
                    }
                }
            }

            // Division of a non-stop control (coupler, tremulant, ...)
            var nsDiv = "";
            if (!stopId && organ.ctrlDiv && organ.ctrlDiv[c.controlId])
                nsDiv = organ.ctrlDiv[c.controlId];          // GrandOrgue couplers
            if (!stopId && !nsDiv) {
                // a) coupler: walk the switch links (up to 3 hops) from the
                //    control to the switch of a key action; its source keyboard
                //    is the division whose keys you press
                var seen = {};
                seen[c.controlId] = true;
                var front = [c.controlId];
                for (var hop = 0; hop < 3 && !nsDiv && front.length; hop++) {
                    var nxt = [];
                    for (var fi = 0; fi < front.length; fi++) {
                        for (var si = 0; si < (organ.swLinks || []).length; si++) {
                            var sl = organ.swLinks[si];
                            if (sl[0] !== front[fi] || seen[sl[1]]) continue;
                            seen[sl[1]] = true;
                            nxt.push(sl[1]);
                            for (var ki = 0; ki < (organ.keyActions || []).length && !nsDiv; ki++)
                                if (organ.keyActions[ki].sw === sl[1])
                                    nsDiv = organ.keyActions[ki].src;
                        }
                    }
                    front = nxt;
                }
                // b) otherwise: an abbreviation in the name ("Tremulant OW")
                //    that fits exactly one division name ("Oberwerk")
                if (!nsDiv) {
                    var txt = label || (organ.controlNames[c.controlId] || "");
                    var toks = txt.match(/\b[A-Z]{2,3}\b/g) || [];
                    for (var ti = 0; ti < toks.length && !nsDiv; ti++) {
                        var hits = [];
                        for (var dk in (organ.divNames || {})) {
                            if (isSubsequence(toks[ti], organ.divNames[dk])) hits.push(dk);
                        }
                        if (hits.length === 1) nsDiv = hits[0];
                    }
                }
            }

            entries.push({
                controlId: c.controlId,
                stopId: stopId,
                name: stopId ? organ.stops[stopId] : "",
                ctrlName: organ.controlNames[c.controlId] || "",
                label: label,
                target: target,
                division: stopId ? (organ.stopDiv[stopId] || "") : nsDiv,
                order: stopId ? (organ.stopOrder[stopId] || 0) : 1000,
                channel: c.channel,
                on: c.on,
                off: c.off,
                via: via
            });

            if (c.off >= 0) {
                var key = c.channel + ":" + c.off;
                offCount[key] = (offCount[key] || 0) + 1;
            }
        }

        entries.sort(function (x, y) {
            var xo = x.on < 0 ? 1000 : x.on;
            var yo = y.on < 0 ? 1000 : y.on;
            return xo - yo;
        });

        var cancels = [];
        for (var key2 in offCount) {
            if (offCount[key2] >= 2) {
                var p = key2.split(":");
                cancels.push({ channel: parseInt(p[0]), note: parseInt(p[1]),
                               count: offCount[key2] });
            }
        }
        return { entries: entries, cancels: cancels };
    }

    // ------------------------------------------------------------------------
    //  GrandOrgue organ definition (.organ, INI format)
    //
    //  Switch numbers as Masterpiece assigns them when it imports a GrandOrgue
    //  organ (src/mp_core/GrandOrgueImport.cpp): [StopNNN] -> 3000+NNN,
    //  [CouplerNNN] -> 4000+NNN, [TremulantNNN] -> 6000+NNN. Same result shape
    //  as parseOrgan(). Divisions are the manuals (pedal = 1, first manual = 2).
    // ------------------------------------------------------------------------
    function parseGrandOrgue(text) {
        var secs = {};
        var order = [];
        var sec = null;
        var lines = text.split("\n");
        for (var i = 0; i < lines.length; i++) {
            var t = lines[i].replace(/\r$/, "").trim();
            if (!t.length || t.charAt(0) === ";") continue;
            var h = /^\[([^\]]+)\]$/.exec(t);
            if (h) { sec = h[1]; if (!(sec in secs)) { secs[sec] = {}; order.push(sec); } continue; }
            var kv = /^([^=]+)=(.*)$/.exec(t);
            if (kv && sec !== null) {
                var k = kv[1].trim();
                if (!(k in secs[sec])) secs[sec][k] = kv[2].trim();
            }
        }

        var stops = {}, stopDiv = {}, stopOrder = {}, divNames = {};
        var links = [], switchNames = {}, ctrlDiv = {}, firstKey = {};

        for (var s = 0; s < order.length; s++) {
            var name = order[s];
            var o = secs[name];
            var m;

            if ((m = /^Stop(\d+)$/i.exec(name))) {
                var sn = parseInt(m[1], 10);
                if (o.Name) {
                    stops["S" + sn] = o.Name;
                    firstKey["S" + sn] = parseInt(o.FirstAccessiblePipeLogicalKeyNumber || "0", 10);
                    links.push([String(3000 + sn), "S" + sn]);
                }
            } else if ((m = /^Coupler(\d+)$/i.exec(name))) {
                var cn = parseInt(m[1], 10);
                if (o.Name) {
                    switchNames["C" + cn] = o.Name;
                    links.push([String(4000 + cn), "C" + cn]);
                }
            } else if ((m = /^Tremulant(\d+)$/i.exec(name))) {
                var tn = parseInt(m[1], 10);
                if (o.Name) {
                    switchNames["T" + tn] = o.Name;
                    links.push([String(6000 + tn), "T" + tn]);
                }
            }
        }

        // manuals: the division of each stop and coupler, in console order
        for (var s2 = 0; s2 < order.length; s2++) {
            var mm = /^Manual(\d+)$/i.exec(order[s2]);
            if (!mm) continue;
            var mo = secs[order[s2]];
            var div = String(parseInt(mm[1], 10) + 1);     // pedal = 1, first manual = 2, ...
            divNames[div] = mo.Name || ("Manual " + mm[1]);
            for (var key in mo) {
                var ks = /^Stop(\d+)$/i.exec(key);
                var kc = /^Coupler(\d+)$/i.exec(key);
                var kt = /^Tremulant(\d+)$/i.exec(key);
                if (ks) {
                    var sk = "S" + parseInt(mo[key], 10);
                    stopDiv[sk] = div;
                    stopOrder[sk] = parseInt(ks[1], 10);
                } else if (kc) {
                    ctrlDiv[String(4000 + parseInt(mo[key], 10))] = div;
                } else if (kt) {
                    ctrlDiv[String(6000 + parseInt(mo[key], 10))] = div;
                }
            }
        }

        // A stop that appears twice in a division (a bass and a treble half) gets
        // a suffix, ordered by the first key it plays.
        var byName = {};
        for (var sk2 in stops) {
            var gk = stopDiv[sk2] + "|" + stops[sk2];
            (byName[gk] = byName[gk] || []).push(sk2);
        }
        for (var gk2 in byName) {
            var grp = byName[gk2];
            if (grp.length < 2) continue;
            grp.sort(function (a, b) { return firstKey[a] - firstKey[b]; });
            for (var gi = 0; gi < grp.length; gi++)
                stops[grp[gi]] += grp.length === 2 ? (gi === 0 ? " (bass)" : " (treble)")
                                                    : " (" + (gi + 1) + ")";
        }

        return { stops: stops, links: links, controlNames: {}, switchNames: switchNames,
                 stopDiv: stopDiv, stopOrder: stopOrder, divNames: divNames,
                 keyActions: [], swLinks: [], ctrlDiv: ctrlDiv, format: "GrandOrgue",
                 title: (secs.Organ && secs.Organ.ChurchName) ? secs.Organ.ChurchName : "" };
    }

    // ------------------------------------------------------------------------
    //  Hauptwerk XML in the long form (one tag per line), as Masterpiece writes
    //  it when it converts a jOrgan disposition. Every <Stop> has a division and
    //  a controlling switch; the controls of the MIDI map are Switch objects
    //  linked to those switches.
    // ------------------------------------------------------------------------
    function xmlText(v) {
        return v.replace(/&apos;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, "<")
                .replace(/&gt;/g, ">").replace(/&amp;/g, "&");
    }

    function parseHauptwerkLong(text, controlSet) {
        function section(type) {
            var a = text.indexOf('<ObjectList ObjectType="' + type + '">');
            if (a < 0) return "";
            var b = text.indexOf("</ObjectList>", a);
            return b < 0 ? "" : text.substring(a, b);
        }
        function blocks(sec, tag) {
            var re = new RegExp("<" + tag + ">([\\s\\S]*?)</" + tag + ">", "g");
            var out = [], m;
            while ((m = re.exec(sec)) !== null) out.push(m[1]);
            return out;
        }
        function field(b, f) {
            var m = new RegExp("<" + f + ">([^<]*)</" + f + ">").exec(b);
            return m ? xmlText(m[1]) : "";
        }

        var stops = {}, stopDiv = {}, stopOrder = {}, divNames = {};
        var links = [], switchNames = {}, controlNames = {};

        var dv = blocks(section("Division"), "Division");
        for (var i = 0; i < dv.length; i++)
            divNames[field(dv[i], "DivisionID")] = field(dv[i], "Name");

        var st = blocks(section("Stop"), "Stop");
        for (var j = 0; j < st.length; j++) {
            var sw = field(st[j], "ControllingSwitchID");
            if (!sw.length) continue;
            stops[sw] = field(st[j], "Name");          // keyed by the switch id
            stopDiv[sw] = field(st[j], "DivisionID");
            stopOrder[sw] = j + 1;
        }

        var tr = blocks(section("Tremulant"), "Tremulant");
        for (var k = 0; k < tr.length; k++) {
            var tsw = field(tr[k], "ControllingSwitchID");
            if (tsw.length) switchNames[tsw] = field(tr[k], "Name");
        }

        var sws = blocks(section("Switch"), "Switch");
        for (var n = 0; n < sws.length; n++) {
            var id = field(sws[n], "SwitchID");
            if (controlSet[id]) controlNames[id] = field(sws[n], "Name");
        }

        var ln = blocks(section("SwitchLinkage"), "SwitchLinkage");
        for (var q = 0; q < ln.length; q++) {
            var a = field(ln[q], "SourceSwitchID"), b = field(ln[q], "DestSwitchID");
            if (controlSet[a] || controlSet[b]) links.push([a, b]);
        }

        var nm = /<Identification_Name>([^<]*)<\/Identification_Name>/.exec(text.substring(0, 4000));
        return { stops: stops, links: links, controlNames: controlNames, switchNames: switchNames,
                 stopDiv: stopDiv, stopOrder: stopOrder, divNames: divNames,
                 keyActions: [], swLinks: [], ctrlDiv: {}, format: "Hauptwerk (converted jOrgan)",
                 title: nm ? xmlText(nm[1]) : "" };
    }

    // Picks the parser from the content of the file. Returns null for a
    // format that is not supported (yet).
    function parseOrganAny(text, controlSet) {
        if (/^\s*\[Organ\]/m.test(text) && /ChurchName\s*=|HauptwerkOrganFileFormatVersion/.test(text))
            return parseGrandOrgue(text);
        if (/<organ\s+version=/.test(text.substring(0, 400)))
            return null;                                  // jOrgan .disposition (not the converted organ.xml)
        if (text.indexOf("<SwitchID>") >= 0 && text.indexOf('<ObjectList ObjectType="Stop">') >= 0)
            return parseHauptwerkLong(text, controlSet);
        var o = parseOrgan(text, controlSet);
        o.format = "Hauptwerk";
        return o;
    }

    // ------------------------------------------------------------------------
    //  Text encoding. Masterpiece reads a definition as UTF-8 when it is valid
    //  UTF-8 and as ISO-8859-1 (Latin-1) otherwise (GrandOrgueImport.cpp); the
    //  same rule is used here. bytes: anything indexable with .length (an
    //  Uint8Array). Returns { text, enc: "utf-8" | "iso-8859-1" }.
    // ------------------------------------------------------------------------
    function decodeBytes(bytes) {
        var n = bytes.length;
        var start = (n >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) ? 3 : 0;
        var CH = 8192;
        var parts = [];
        var buf = [];
        var utf8 = true;
        var i = start;
        while (i < n) {
            var b = bytes[i];
            var cp;
            if (b < 0x80) { cp = b; i++; }
            else {
                var need = (b >= 0xC2 && b <= 0xDF) ? 1 : (b >= 0xE0 && b <= 0xEF) ? 2
                         : (b >= 0xF0 && b <= 0xF4) ? 3 : -1;
                if (need < 0 || i + need > n - 1) { utf8 = false; break; }
                cp = b & (need === 1 ? 0x1F : need === 2 ? 0x0F : 0x07);
                for (var k = 1; k <= need; k++) {
                    var c = bytes[i + k];
                    if ((c & 0xC0) !== 0x80) { utf8 = false; break; }
                    cp = (cp << 6) | (c & 0x3F);
                }
                if (!utf8) break;
                if ((need === 2 && cp < 0x800) || (need === 3 && (cp < 0x10000 || cp > 0x10FFFF))
                    || (cp >= 0xD800 && cp <= 0xDFFF)) { utf8 = false; break; }
                i += need + 1;
            }
            if (cp >= 0x10000) {
                cp -= 0x10000;
                buf.push(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
            } else buf.push(cp);
            if (buf.length >= CH) { parts.push(String.fromCharCode.apply(null, buf)); buf = []; }
        }
        if (utf8) {
            if (buf.length) parts.push(String.fromCharCode.apply(null, buf));
            return { text: parts.join(""), enc: "utf-8" };
        }
        // not UTF-8: every byte is one character
        parts = [];
        for (var p = start; p < n; p += CH) {
            var chunk = [];
            for (var q = p; q < Math.min(p + CH, n); q++) chunk.push(bytes[q]);
            parts.push(String.fromCharCode.apply(null, chunk));
        }
        return { text: parts.join(""), enc: "iso-8859-1" };
    }

    // true when text shows the damage of a non-UTF-8 file read as UTF-8
    // (U+FFFD, or a "?" between letters as in "R?rfl?jt")
    function looksMisdecoded(text) {
        return text.indexOf("�") >= 0 || /[A-Za-z]\?[a-z]/.test(text);
    }

    // END PARSER

    // ========================================================================
    //  Helpers, settings
    // ========================================================================
    function urlToPath(u) {
        var s = u.toString();
        if (!/^file:/i.test(s)) return s;
        s = s.replace(/^file:\/\/\//, Qt.platform.os === "windows" ? "" : "/");
        return decodeURIComponent(s);
    }

    function dirname(p) { return p.slice(0, Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\"))); }

    function openAt(dialog, path) {
        var d = dirname(path.trim());
        if (d.length) dialog.folder = d;
        dialog.open();
    }

    // Encoding note of the last readText(): "", "ISO-8859-1", or a warning.
    property string readNote: ""

    // Reads a text file with the right encoding. FileIO.read() decodes as
    // UTF-8, which destroys the accented letters of a Latin-1 file. The raw
    // bytes can be read with XMLHttpRequest, but Qt only allows that when
    // MuseScore is started with QML_XHR_ALLOW_FILE_READ=1. Without it FileIO
    // is used and a damaged result is reported.
    function readText(path, io) {
        readNote = "";
        var why = [];
        var p = path.replace(/\\/g, "/");
        var url = "file://" + (/^[A-Za-z]:/.test(p) ? "/" : "") + encodeURI(p).replace(/#/g, "%23");

        // 1. raw bytes
        try {
            var xhr = new XMLHttpRequest();
            xhr.open("GET", url, false);
            xhr.responseType = "arraybuffer";
            xhr.send();
            if (xhr.response && xhr.response.byteLength > 0) {
                var d = decodeBytes(new Uint8Array(xhr.response));
                if (d.enc !== "utf-8") readNote = "file read as ISO-8859-1";
                return d.text;
            }
            why.push("bytes: empty answer, status " + xhr.status);
        } catch (e) { why.push("bytes: " + e); }

        // 2. text with a forced Latin-1 reading
        try {
            var x2 = new XMLHttpRequest();
            x2.open("GET", url, false);
            x2.overrideMimeType("text/plain; charset=iso-8859-1");
            x2.send();
            if (x2.responseText && x2.responseText.length > 0 && !looksMisdecoded(x2.responseText)) {
                var t2 = x2.responseText;
                // a UTF-8 file read as Latin-1 shows "\u00c3\u00b6" for "\u00f6": undo that
                if (/[\u00c2-\u00c5][\u0080-\u00bf]/.test(t2)) {
                    var bs = [];
                    for (var i = 0; i < t2.length; i++) bs.push(t2.charCodeAt(i) & 255);
                    t2 = decodeBytes(bs).text;
                } else readNote = "file read as ISO-8859-1";
                return t2;
            }
            why.push("text: " + (x2.responseText ? "unusable" : "empty") + ", status " + x2.status);
        } catch (e2) { why.push("text: " + e2); }

        // 3. FileIO (decodes as UTF-8)
        io.source = path;
        var t = "" + io.read();
        if (looksMisdecoded(t))
            readNote = "WARNING: this file is not UTF-8, so accented letters are lost (MuseScore does not "
                     + "allow reading its raw bytes). Fix: convert it with   iconv -f ISO-8859-1 -t UTF-8 "
                     + "old.organ > new.organ   and choose new.organ here, or start MuseScore with "
                     + "QML_XHR_ALLOW_FILE_READ=1.";
        console.log("readText: " + why.join("; "));
        return t;
    }

    function cfgPath() { return urlToPath(Qt.resolvedUrl("masterpiece-registration.json")); }

    // ------------------------------------------------------------------------
    //  Organ list (kept in masterpiece-registration.json next to this file;
    //  the file is plain, indented JSON and can be edited by hand)
    // ------------------------------------------------------------------------
    property var organs: []            // [{ name, midi, organ }]
    property int curOrgan: -1
    property bool addMode: false       // the add/edit form is open
    property int editIndex: -1         // -1 = adding a new organ
    property var organNames: organs.map(function (o) { return o.name; })

    // Name of the organ as stored in the definition (<Identification_Name>).
    function readOrganName(path) {
        try {
            fOrgan.source = path;
            if (!fOrgan.exists()) return "";
            var txt = readText(path, fOrgan);
            var m = /<Identification_Name>([^<]*)<\/Identification_Name>/.exec(txt)
                    || /^ChurchName=(.*)$/m.exec(txt);
            return m ? xmlText(m[1].replace(/\r$/, "")).trim() : "";
        } catch (e) { return ""; }
    }

    function baseName(p) {
        var s = p.slice(Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\")) + 1);
        var dot = s.lastIndexOf(".");
        return dot > 0 ? s.slice(0, dot) : s;
    }

    function applyFields(i) {
        if (i >= 0 && i < organs.length) {
            nameField.text = organs[i].name;
            midiField.text = organs[i].midi;
            organField.text = organs[i].organ;
        } else {
            nameField.text = "";
            midiField.text = "";
            organField.text = "";
        }
    }

    function selectOrgan(i) {
        curOrgan = i;
        organBox.currentIndex = i;
        applyFields(i);
        loadFiles();
    }

    function startEdit(i) {
        editIndex = i;
        applyFields(i);
        addMode = true;
    }

    function cancelEdit() {
        addMode = false;
        applyFields(curOrgan);
        if (organs.length === 0)
            setStatus("No organ yet. Use 'Add organ...'.");
    }

    function saveOrgan() {
        var mp = midiField.text.trim();
        var op = organField.text.trim();
        if (!mp.length || !op.length) { setStatus("Choose both files first."); return; }
        fMidi.source = mp;
        if (!fMidi.exists()) { setStatus("File not found: " + mp); return; }
        fOrgan.source = op;
        if (!fOrgan.exists()) { setStatus("File not found: " + op); return; }
        var nm = nameField.text.trim() || readOrganName(op) || baseName(op);
        var entry = { name: nm, midi: mp, organ: op };
        var list = organs.slice();
        var idx;
        if (editIndex >= 0 && editIndex < list.length) { list[editIndex] = entry; idx = editIndex; }
        else { list.push(entry); idx = list.length - 1; }
        organs = list;
        addMode = false;
        selectOrgan(idx);
    }

    function removeOrgan() {
        if (curOrgan < 0 || curOrgan >= organs.length) return;
        var removed = organs[curOrgan].name;
        var list = organs.slice();
        list.splice(curOrgan, 1);
        organs = list;
        if (organs.length > 0) {
            selectOrgan(Math.min(curOrgan, organs.length - 1));
            setStatus("Removed '" + removed + "' from the list (files are untouched).");
        } else {
            panelGroups = [];
            stopModel.clear();
            curOrgan = -1;
            saveCfg();
            startEdit(-1);
            setStatus("Removed '" + removed + "'. No organ left: add one.");
        }
    }

    function loadCfg() {
        var o = {};
        try {
            cfg.source = cfgPath();
            if (cfg.exists()) o = JSON.parse(cfg.read());
        } catch (e) { console.log("loadCfg: " + e); o = {}; }

        if (o.dur !== undefined) durationBox.currentIndex = o.dur;
        if (o.disp !== undefined) displayBox.currentIndex = o.disp;
        if (o.view !== undefined) viewBox.currentIndex = o.view;

        var start = 0;
        if (o.organs && o.organs.length) {
            organs = o.organs;
            if (o.last !== undefined && o.last >= 0 && o.last < organs.length) start = o.last;
        } else if (o.midi && o.organ) {
            // settings of version 0.2 and older: one pair of files
            organs = [{ name: readOrganName(o.organ) || baseName(o.organ),
                        midi: o.midi, organ: o.organ }];
        }

        if (organs.length > 0) {
            selectOrgan(start);
        } else {
            startEdit(-1);
            setStatus("Add an organ: choose its MIDI map (.mpmidi) and its organ definition.");
        }
    }

    function saveCfg() {
        try {
            cfg.source = cfgPath();
            cfg.write(JSON.stringify({ organs: organs, last: curOrgan,
                                       dur: durationBox.currentIndex,
                                       disp: displayBox.currentIndex,
                                       view: viewBox.currentIndex }, null, 2));
        } catch (e) { console.log("saveCfg: " + e); }
    }

    function setStatus(t) { statusLabel.text = t; console.log(t); }

    function describeNote(n) { return n < 0 ? "-" : noteName(n) + " (" + n + ")"; }

    Component.onCompleted: loadCfg()

    // ========================================================================
    //  Action
    // ========================================================================
    function loadFiles() {
        saveCfg();
        panelGroups = [];          // before clearing the model the buttons read
        stopModel.clear();
        cancelNote = -1;

        var mp = midiField.text.trim();
        var op = organField.text.trim();
        if (!mp.length) { setStatus("Please choose the .mpmidi file."); return; }
        if (!op.length) { setStatus("Please choose the organ definition file."); return; }

        fMidi.source = mp;
        if (!fMidi.exists()) { setStatus("File not found: " + mp); return; }
        fOrgan.source = op;
        if (!fOrgan.exists()) { setStatus("File not found: " + op); return; }

        var rows = parseMidiMap("" + fMidi.read());
        if (rows.length === 0) {
            setStatus("No 'note ... switch ...' lines found in the MIDI map.");
            return;
        }

        var controlSet = {};
        for (var i = 0; i < rows.length; i++)
            controlSet[rows[i].controlId] = true;

        setStatus("Reading the organ definition...");
        var organ = parseOrganAny(readText(op, fOrgan), controlSet);
        var encNote = readNote;
        if (!organ) {
            setStatus("This is a jOrgan .disposition file. Masterpiece converts it to an organ.xml "
                      + "when you install the organ: please choose that organ.xml instead.");
            return;
        }
        var res = buildStops(rows, organ);

        var unresolved = 0;
        for (var k = 0; k < res.entries.length; k++) {
            var e = res.entries[k];
            var ok = e.stopId !== "" || e.label !== "";
            if (!ok) unresolved++;
            stopModel.append({
                ok: ok,
                sel: false,
                onNote: e.on,
                // not a stop (coupler, tremulant, ...): show the control's own
                // name without the "CustPg1_" prefix, e.g. "Coupler 1006"
                stopName: e.stopId !== "" ? e.name
                          : (e.label !== "" ? e.label
                             : (e.ctrlName ? e.ctrlName.replace(/^CustPg\d+_/, "") : "(stop not found)")),
                onText: "ON " + describeNote(e.on),
                offText: "OFF " + describeNote(e.off),
                chText: "ch " + e.channel,
                detail: "control " + e.controlId
                        + (e.stopId !== "" ? " > stop " + e.stopId + " (" + e.via + ")"
                           : (e.label !== "" ? " > switch " + e.target : ""))
            });
        }

        var txt = "[" + organ.format + "] " + res.entries.length + " mapped controls, "
                + (res.entries.length - unresolved) + " resolved to a stop";
        if (unresolved > 0) txt += ", " + unresolved + " NOT resolved";
        txt += ".";
        if (encNote.length) txt += "  (" + encNote + ")";
        for (var c = 0; c < res.cancels.length; c++) {
            var cn = res.cancels[c];
            txt += "  Cancel note: " + describeNote(cn.note) + " on ch " + cn.channel
                 + " switches off " + cn.count + " stops.";
        }
        if (res.cancels.length > 0) cancelNote = res.cancels[0].note;
        tickRev++;
        panelGroups = buildPanelGroups(res.entries, organ.divNames);
        var gs = [];
        for (var g = 0; g < panelGroups.length; g++)
            gs.push(panelGroups[g].name + " " + panelGroups[g].idx.length);
        var nDiv = 0;
        for (var dk in organ.stopDiv) nDiv++;
        setStatus(txt + "   Divisions: " + gs.join(", ") + "   (stops with a division: " + nDiv + ")");
    }

    function setSel(i, v) {
        stopModel.setProperty(i, "sel", v);
        tickRev++;
    }

    function clearTicks() {
        for (var i = 0; i < stopModel.count; i++)
            stopModel.setProperty(i, "sel", false);
        tickRev++;
    }

    // Groups the rows of stopModel by division for the panel view: highest
    // division number first (like a console: top manual on top, pedal last),
    // stops in the order of the definition. Couplers, tremulants and anything
    // without a division go into a last group.
    function buildPanelGroups(entries, divNames) {
        var byKey = {};
        for (var i = 0; i < entries.length; i++) {
            var e = entries[i];
            var key = e.division !== "" ? e.division : (e.stopId ? "0" : "-1");
            if (!(key in byKey)) {
                var nm = key === "-1" ? "Couplers, tremulants, other"
                       : (key === "0" ? "Stops"
                          : (divNames[key] || ("Division " + key)));
                byKey[key] = { key: parseInt(key), name: nm, items: [] };
            }
            byKey[key].items.push({ row: i, order: e.order, on: e.on });
        }
        var groups = [];
        for (var k in byKey) {
            byKey[k].items.sort(function (a, b) {
                return (a.order - b.order) || (a.on - b.on);
            });
            groups.push({ key: byKey[k].key, name: byKey[k].name,
                          idx: byKey[k].items.map(function (x) { return x.row; }) });
        }
        groups.sort(function (a, b) { return b.key - a.key; });
        return groups;
    }

    // Position of the current selection: a range selection or one clicked
    // note/rest. Returns { staff, tick } or null.
    function selectionTarget() {
        if (!curScore) return null;
        var c = curScore.newCursor();
        c.rewind(Cursor.SELECTION_START);
        if (c.segment) return { staff: c.staffIdx, tick: c.tick };
        var els = curScore.selection.elements;
        if (!els || els.length === 0) return null;
        var el = els[0];
        var seg = el;
        while (seg && seg.type !== Element.SEGMENT) seg = seg.parent;
        if (!seg) return null;
        return { staff: Math.floor(el.track / 4), tick: seg.tick };
    }

    // Cancel note + ON note of every ticked stop, sorted by pitch.
    function registrationPitches() {
        var p = [];
        if (cancelNote >= 0) p.push(cancelNote);
        for (var i = 0; i < stopModel.count; i++) {
            var m = stopModel.get(i);
            if (m.sel && m.onNote >= 0 && p.indexOf(m.onNote) < 0) p.push(m.onNote);
        }
        p.sort(function (a, b) { return a - b; });
        return p;
    }

    // ------------------------------------------------------------------------
    //  Report: every registration on the staff of the current selection, with
    //  its measure. Chords that contain anything but this organ's keyswitch
    //  notes (music on the same staff) are ignored.
    // ------------------------------------------------------------------------
    function buildReport(changesOnly) {
        if (stopModel.count === 0) return "Load an organ first.";
        var t = selectionTarget();
        if (!t) return "Select a note or rest on the registration staff first.";

        // start tick and number of every measure (a pickup measure that is
        // marked as irregular is not counted, as in MuseScore)
        var starts = [];
        var labels = [];
        var m = curScore.firstMeasure;
        var n = 0;
        while (m) {
            var irregular = false;
            try { irregular = (m.irregular === true); } catch (e) { }
            if (irregular) labels.push("0"); else { n++; labels.push("" + n); }
            starts.push(m.firstSegment.tick);
            m = m.nextMeasure;
        }

        // row of every known ON note, and the division group of every row
        var rowOf = {};
        for (var i = 0; i < stopModel.count; i++) {
            var on = stopModel.get(i).onNote;
            if (on >= 0) rowOf[on] = i;
        }
        var known = knownPitchSet();

        var c = curScore.newCursor();
        c.staffIdx = t.staff;
        c.voice = 0;
        c.rewind(Cursor.SCORE_START);

        var out = [];
        var prev = {};
        var mi = 0;
        var count = 0;
        while (c.segment) {
            if (c.element && c.element.type === Element.CHORD) {
                var notes = c.element.notes;
                var isReg = notes.length > 0;
                var rows = {};
                for (var j = 0; j < notes.length; j++) {
                    var pit = notes[j].pitch;
                    if (!known[pit]) { isReg = false; break; }
                    if (rowOf[pit] !== undefined) rows[rowOf[pit]] = true;
                }
                if (isReg) {
                    var tk = c.tick;
                    while (mi + 1 < starts.length && starts[mi + 1] <= tk) mi++;
                    var head = "M" + (labels[mi] === "0" ? "(pickup)" : labels[mi]);
                    var off = tk - starts[mi];
                    if (off > 0) head += "  beat " + (Math.round((1 + off / 480) * 100) / 100);
                    count++;

                    var lines = [];
                    for (var g = 0; g < panelGroups.length; g++) {
                        var names = [], added = [], removed = [];
                        for (var k = 0; k < panelGroups[g].idx.length; k++) {
                            var r = panelGroups[g].idx[k];
                            var nm = stopModel.get(r).stopName;
                            if (rows[r]) names.push(nm);
                            if (rows[r] && !prev[r]) added.push(nm);
                            if (!rows[r] && prev[r]) removed.push(nm);
                        }
                        if (!changesOnly) {
                            if (names.length) lines.push("   " + panelGroups[g].name + ": " + names.join(", "));
                        } else {
                            if (added.length) lines.push("   + " + panelGroups[g].name + ": " + added.join(", "));
                            if (removed.length) lines.push("   - " + panelGroups[g].name + ": " + removed.join(", "));
                        }
                    }
                    if (!lines.length)
                        lines.push(changesOnly ? "   (no change)" : "   (all stops off)");
                    out.push(head + "\n" + lines.join("\n"));
                    prev = rows;
                }
            }
            c.next();
        }
        if (!out.length) return "No registration found on staff " + (t.staff + 1) + " (voice 1).";
        return count + " registration" + (count === 1 ? "" : "s") + " on staff " + (t.staff + 1)
               + (changesOnly ? " (changes only)" : "") + "\n\n" + out.join("\n\n");
    }

    function openReport() {
        reportText.text = buildReport(changesBox.checked);
        reportPopup.open();
    }

    // Every note this organ's registrations may contain: the cancel note and
    // the ON note of every stop.
    function knownPitchSet() {
        var k = {};
        if (cancelNote >= 0) k[cancelNote] = true;
        for (var i = 0; i < stopModel.count; i++) {
            var n = stopModel.get(i).onNote;
            if (n >= 0) k[n] = true;
        }
        return k;
    }

    // Ticks the stops of the registration chord at the selected position.
    function readAtCursor() {
        if (stopModel.count === 0) { setStatus("Load an organ first."); return; }
        var t = selectionTarget();
        if (!t) { setStatus("Select the registration (a note of its chord) on the registration staff first."); return; }

        var r = curScore.newCursor();
        r.staffIdx = t.staff;
        r.voice = 0;
        r.rewindToTick(t.tick);
        if (!r.element || r.element.type !== Element.CHORD) {
            setStatus("No chord at staff " + (t.staff + 1) + ", tick " + t.tick
                      + " (voice 1). Select a note of a registration.");
            return;
        }

        var have = {};
        var unknown = [];
        var known = knownPitchSet();
        var notes = r.element.notes;
        for (var j = 0; j < notes.length; j++) {
            have[notes[j].pitch] = true;
            if (!known[notes[j].pitch]) unknown.push(noteName(notes[j].pitch));
        }

        var ticked = 0;
        for (var i = 0; i < stopModel.count; i++) {
            var on = stopModel.get(i).onNote;
            var v = on >= 0 && have[on] === true;
            stopModel.setProperty(i, "sel", v);
            if (v) ticked++;
        }
        tickRev++;

        var msg = "Read " + notes.length + " notes: " + ticked + " stops ticked";
        msg += (cancelNote >= 0 && have[cancelNote]) ? ", cancel note present." : ", NO cancel note in this chord.";
        if (unknown.length) msg += "  Not keyswitches of this organ: " + unknown.join(" ") + ".";
        setStatus(msg);
    }

    function insertRegistration() {
        if (stopModel.count === 0) { setStatus("Load the files first."); return; }
        var t = selectionTarget();
        if (!t) { setStatus("Select a rest on the registration staff first."); return; }

        var pitches = registrationPitches();
        if (pitches.length === 0) { setStatus("Nothing to insert: no cancel note and no stop ticked."); return; }

        var c = curScore.newCursor();
        c.staffIdx = t.staff;
        c.voice = 0;
        c.rewindToTick(t.tick);
        var isRest = c.element && c.element.type === Element.REST;
        var isChord = c.element && c.element.type === Element.CHORD;
        if (!isRest && !isChord) {
            setStatus("The selected position is not a rest or a registration chord in voice 1. "
                      + "Select a rest on the registration staff.");
            return;
        }

        var d = durations[durationBox.currentIndex];
        if (isChord) {
            // replace an existing registration: only when it consists of
            // keyswitch notes and nothing else, and keep its length
            var known = knownPitchSet();
            var en = c.element.notes;
            for (var ei = 0; ei < en.length; ei++) {
                if (!known[en[ei].pitch]) {
                    setStatus("The chord here contains notes that are not keyswitches of this organ "
                              + "(" + noteName(en[ei].pitch) + "): not replaced.");
                    return;
                }
            }
            var ad = c.element.actualDuration;
            if (ad && ad.numerator > 0 && ad.denominator > 0)
                d = [ad.numerator, ad.denominator];
        }
        var err = "";
        curScore.startCmd();
        try {
            c.setDuration(d[0], d[1]);
            for (var k = 0; k < pitches.length; k++)
                c.addNote(pitches[k], k > 0);

            // Draw the noteheads inside the staff instead of on a tower of
            // ledger lines. Only the drawing changes, not the pitch. Line 0 is
            // the top staff line, 8 the bottom one: lowest pitch lowest.
            if (displayBox.currentIndex === 0) {
                var f = curScore.newCursor();
                f.staffIdx = t.staff;
                f.voice = 0;
                f.rewindToTick(t.tick);
                if (f.element && f.element.type === Element.CHORD) {
                    var ns = f.element.notes;      // ascending pitch
                    for (var q = 0; q < ns.length; q++) {
                        ns[q].fixed = true;
                        ns[q].fixedLine = Math.max(8 - q, 0);
                    }
                    try { f.element.noStem = true; } catch (eS) { }
                }
            }
        } catch (e) { err = "" + e; }
        curScore.endCmd();

        // read back what is really in the score
        var r = curScore.newCursor();
        r.staffIdx = t.staff;
        r.voice = 0;
        r.rewindToTick(t.tick);
        var got = [];
        if (r.element && r.element.type === Element.CHORD)
            for (var j = 0; j < r.element.notes.length; j++)
                got.push(noteName(r.element.notes[j].pitch));
        var want = pitches.map(function (n) { return noteName(n); });
        var msg = (isChord ? "Replaced with " : "Inserted ") + got.length + " of " + want.length + " notes at staff "
                + (t.staff + 1) + ", tick " + t.tick + ": " + got.join(" ");
        if (got.length !== want.length) msg += "   (expected: " + want.join(" ") + ")";
        if (err.length) msg += "   ERROR: " + err;
        if (cancelNote < 0) msg += "   (no cancel note in this map)";
        setStatus(msg);
    }

    // ========================================================================
    //  UI
    // ========================================================================
    FileDialog {
        id: midiDialog
        type: FileDialog.Load
        title: "Choose the Masterpiece MIDI map (.mpmidi)"
        onAccepted: { midiField.text = urlToPath(filePath); }
    }

    FileDialog {
        id: organDialog
        type: FileDialog.Load
        title: "Choose the organ definition (OrganDefinitions/...)"
        onAccepted: {
            organField.text = urlToPath(filePath);
            // fill in the name from the definition when it is still empty
            if (!nameField.text.trim().length)
                nameField.text = readOrganName(organField.text);
        }
    }

    // Follow MuseScore's active theme (light or dark).
    SystemPalette { id: sp; colorGroup: SystemPalette.Active }
    property bool darkTheme: (0.299 * sp.window.r + 0.587 * sp.window.g + 0.114 * sp.window.b) < 0.5
    property color shadeBase: darkTheme ? Qt.darker(sp.window, 1.35) : Qt.lighter(sp.window, 1.12)
    property color shadeButton: darkTheme ? Qt.lighter(sp.window, 1.45) : Qt.darker(sp.window, 1.08)
    property color softText: Qt.rgba(sp.windowText.r, sp.windowText.g, sp.windowText.b, 0.5)

    Pane {
        anchors.fill: parent
        padding: 0
        background: Rectangle { color: sp.window }
        palette.window: sp.window
        palette.windowText: sp.windowText
        palette.text: sp.windowText
        palette.base: shadeBase
        palette.button: shadeButton
        palette.buttonText: sp.windowText
        palette.highlight: "#3b82f6"
        palette.highlightedText: "#ffffff"
        palette.placeholderText: softText
        palette.mid: softText
        palette.dark: softText

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Label { text: "Organ:"; font.bold: true }
                ComboBox {
                    id: organBox
                    Layout.fillWidth: true
                    model: organNames
                    enabled: !addMode && organs.length > 0
                    onActivated: selectOrgan(currentIndex)
                }
                Button { text: "Add organ..."; enabled: !addMode; onClicked: startEdit(-1) }
                Button { text: "Edit..."; enabled: !addMode && curOrgan >= 0; onClicked: startEdit(curOrgan) }
                Button { text: "Remove"; enabled: !addMode && curOrgan >= 0; onClicked: removeOrgan() }
            }

            // ---- add / edit form (hidden while an organ is selected) ----
            ColumnLayout {
                visible: addMode
                Layout.fillWidth: true
                spacing: 6

                Label { text: "Name (filled in from the organ definition when left empty)"; font.bold: true }
                TextField { id: nameField; Layout.fillWidth: true }

                Label { text: "Masterpiece MIDI map (.mpmidi)"; font.bold: true }
                RowLayout {
                    Layout.fillWidth: true
                    TextField {
                        id: midiField
                        Layout.fillWidth: true
                        placeholderText: "~/.config/Masterpiece/midi/<organ>.mpmidi"
                    }
                    Button { text: "Browse..."; onClicked: openAt(midiDialog, midiField.text) }
                }

                Label { text: "Organ definition (OrganDefinitions/...)"; font.bold: true }
                RowLayout {
                    Layout.fillWidth: true
                    TextField {
                        id: organField
                        Layout.fillWidth: true
                        placeholderText: "~/.config/Masterpiece/Packaged/<id>/OrganDefinitions/<organ>.Organ_Hauptwerk_xml"
                    }
                    Button { text: "Browse..."; onClicked: openAt(organDialog, organField.text) }
                }

                RowLayout {
                    Button { text: "Save organ"; highlighted: true; onClicked: saveOrgan() }
                    Button { text: "Cancel"; onClicked: cancelEdit() }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Label {
                    id: statusLabel
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: ""
                }
                Label { text: "View:" }
                ComboBox {
                    id: viewBox
                    model: ["Panel", "List"]
                    currentIndex: 0
                    onActivated: { tickRev++; saveCfg(); }
                }
            }

            // ---- Panel view: one row of toggle buttons per division ----
            Flickable {
                id: panelFlick
                visible: viewBox.currentIndex === 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: panelCol.implicitHeight + 8
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: panelCol
                    width: panelFlick.width - 14
                    spacing: 10

                    Repeater {
                        model: panelGroups
                        delegate: ColumnLayout {
                            id: grpItem
                            Layout.fillWidth: true
                            spacing: 4
                            property var grp: modelData

                            Label {
                                text: grpItem.grp.name
                                font.bold: true
                                font.pixelSize: 15
                                color: "#d4a017"
                            }
                            Flow {
                                Layout.fillWidth: true
                                spacing: 6
                                Repeater {
                                    model: grpItem.grp.idx
                                    delegate: Button {
                                        id: sb
                                        property int mi: modelData
                                        property var row: stopModel.get(mi)
                                        width: 118
                                        height: 46
                                        checkable: true
                                        enabled: row.onNote >= 0
                                        checked: { tickRev; return stopModel.get(mi).sel; }
                                        onToggled: {
                                            setSel(mi, checked);
                                            checked = Qt.binding(function () {
                                                tickRev; return stopModel.get(mi).sel; });
                                        }
                                        background: Rectangle {
                                            radius: 4
                                            color: sb.checked ? "#b45309" : shadeButton
                                            border.width: 1
                                            border.color: sb.checked ? "#fbbf24" : softText
                                            opacity: sb.enabled ? 1.0 : 0.4
                                        }
                                        contentItem: Column {
                                            anchors.centerIn: parent
                                            Label {
                                                width: sb.width - 8
                                                horizontalAlignment: Text.AlignHCenter
                                                elide: Text.ElideRight
                                                font.bold: true
                                                font.pixelSize: 12
                                                color: sb.checked ? "#ffffff" : (sb.row.ok ? sp.windowText : "#d97706")
                                                text: sb.row.stopName
                                            }
                                            Label {
                                                width: sb.width - 8
                                                horizontalAlignment: Text.AlignHCenter
                                                font.pixelSize: 10
                                                color: sb.checked ? "#fde68a" : softText
                                                text: sb.row.onNote >= 0 ? noteName(sb.row.onNote) : "-"
                                            }
                                        }
                                        ToolTip.visible: hovered
                                        ToolTip.delay: 500
                                        ToolTip.text: sb.row.stopName + "   " + sb.row.onText
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---- List view ----
            ListView {
                id: stopList
                visible: viewBox.currentIndex === 1
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: stopModel
                ScrollBar.vertical: ScrollBar { }
                // One row per stop; the technical details sit last and are the
                // only part that can be cut off on a narrow window.
                delegate: RowLayout {
                    id: stopRow
                    width: stopList.width
                    spacing: 14
                    property color rowColor: model.ok ? sp.windowText : "#d97706"

                    CheckBox {
                        id: tick
                        enabled: model.onNote >= 0
                        checked: model.sel
                        onToggled: {
                            setSel(index, checked);
                            // a user click breaks the binding; restore it so
                            // "Clear ticks" keeps working
                            checked = Qt.binding(function () { return model.sel; });
                        }
                    }
                    Label {
                        Layout.preferredWidth: 230
                        elide: Text.ElideRight
                        font.bold: true
                        color: stopRow.rowColor
                        text: model.stopName
                    }
                    Label {
                        Layout.preferredWidth: 110
                        font.family: monoFont
                        color: stopRow.rowColor
                        text: model.onText
                    }
                    Label {
                        Layout.preferredWidth: 120
                        font.family: monoFont
                        color: stopRow.rowColor
                        text: model.offText
                    }
                    Label {
                        Layout.preferredWidth: 46
                        font.family: monoFont
                        color: stopRow.rowColor
                        text: model.chText
                    }
                    Label {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        color: softText
                        text: model.detail
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 8
                Label { text: "Note value:" }
                ComboBox {
                    id: durationBox
                    model: ["1/4", "1/8", "1/16", "1/32"]
                    currentIndex: 2
                    onActivated: saveCfg()
                }
                Label { text: "Display:" }
                ComboBox {
                    id: displayBox
                    model: ["in staff", "ledger lines"]
                    currentIndex: 0
                    onActivated: saveCfg()
                }
                Button { text: "Clear ticks"; onClicked: clearTicks() }
                Button { text: "Read at cursor"; onClicked: readAtCursor() }
                Button { text: "Report..."; onClicked: openReport() }
                Button {
                    text: "Insert registration"
                    highlighted: true
                    onClicked: insertRegistration()
                }
                Button { text: "Reload"; enabled: curOrgan >= 0 && !addMode; onClicked: loadFiles() }
                Button { text: "Close"; onClicked: { saveCfg(); quit(); } }
            }

            Label {
                Layout.fillWidth: true
                font.pixelSize: 11
                color: softText
                elide: Text.ElideRight
                text: "Masterpiece registration " + version + "   \u00b7   \u00a9 2026 Diego Denolf   \u00b7   GPL-3.0"
                      + "   \u00b7   for Masterpiece Organ, masterpieceorgan.com"
            }
        }
    }

    // ---- report window ----
    Popup {
        id: reportPopup
        parent: Overlay.overlay
        anchors.centerIn: Overlay.overlay
        width: Math.min(820, Overlay.overlay ? Overlay.overlay.width - 40 : 820)
        height: Math.min(600, Overlay.overlay ? Overlay.overlay.height - 40 : 600)
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape

        background: Rectangle { color: sp.window; border.color: softText; radius: 6 }

        // A popup does not inherit the palette of the Pane: set it here so
        // the check box, buttons and labels follow MuseScore's theme.
        palette.window: sp.window
        palette.windowText: sp.windowText
        palette.text: sp.windowText
        palette.base: shadeBase
        palette.button: shadeButton
        palette.buttonText: sp.windowText
        palette.highlight: "#3b82f6"
        palette.highlightedText: "#ffffff"
        palette.mid: softText
        palette.dark: softText

        contentItem: ColumnLayout {
            spacing: 8
            Label { text: "Registrations in the score"; font.bold: true; font.pixelSize: 15; color: sp.windowText }
            RowLayout {
                CheckBox {
                    id: changesBox
                    text: "Changes only"
                    palette.windowText: sp.windowText
                    palette.text: sp.windowText
                    contentItem: Text {
                        leftPadding: changesBox.indicator.width + changesBox.spacing
                        verticalAlignment: Text.AlignVCenter
                        font: changesBox.font
                        color: sp.windowText
                        text: changesBox.text
                    }
                    onToggled: reportText.text = buildReport(checked)
                }
                Item { Layout.fillWidth: true }
                Button {
                    text: "Copy"
                    onClicked: { reportText.selectAll(); reportText.copy(); reportText.deselect(); }
                }
                Button { text: "Close"; onClicked: reportPopup.close() }
            }
            ScrollView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                TextArea {
                    id: reportText
                    readOnly: true
                    selectByMouse: true
                    wrapMode: TextEdit.Wrap
                    font.family: monoFont
                    color: sp.windowText
                    background: Rectangle { color: sp.base }
                }
            }
        }
    }
}
