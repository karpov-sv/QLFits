import Foundation

/// What the times of a light curve are as dates of the calendar. They are as in the file, not converted to UTC: other time scales differ
/// by about a minute, and barycentric times by up to 8 more.
struct DateAxis: Encodable, Equatable {
    /// Seconds of the Unix time when the times are 0, and in a unit of them.
    let zero, unit: Double

    /// By the name of the column, or by the header. Nil if the zero is not known, or that makes no sense.
    init?(_ column: FITSColumn, _ header: FITSHeader, times: [Double]) {
        let name = column.name.lowercased()
        guard let first = times.first(where: \.isFinite), let days = Self.daysInUnit(column, header) else { return nil }
        /// Either a single number, or its whole and fractional parts.
        func reference(_ key: String) -> Double? {
            header.double(key + "I").map { $0 + (header.double(key + "F") ?? 0) } ?? header.double(key)
        }
        let julian: Double?
        if abs(first * days) >= 1_000_000 {
            julian = days == 1 ? 0 : nil
        } else if name.contains("mjd") {
            julian = 2_400_000.5
        } else if let known = reference("BJDREF") ?? reference("JDREF") {
            julian = known
        } else if let known = reference("MJDREF") {
            julian = known + 2_400_000.5
        } else {
            julian = name.contains("btjd") ? 2_457_000 : name.contains("bkjd") ? 2_454_833 : nil
        }
        // From 1585 to 2406
        guard let julian = julian, (2_300_000...2_600_000).contains(julian + first * days) else { return nil }
        (zero, unit) = ((julian - 2_440_587.5) * 86400, days * 86400)
    }

    /// By the column, or its name, or the header. Kepler has the date that days are counted from in place of the unit.
    private static func daysInUnit(_ column: FITSColumn, _ header: FITSHeader) -> Double? {
        func known(_ text: String) -> Double? {
            let text = text.trimmingCharacters(in: .whitespaces).lowercased()
            switch text {
            case "d", "day", "days": return 1
            case "h", "hr", "hour", "hours": return 1 / 24
            case "min", "minute", "minutes": return 1 / 1440
            case "s", "sec", "secs", "second", "seconds": return 1 / 86400
            default: return text.contains("jd") || text.contains("day") ? 1 : nil
            }
        }
        if let unit = column.unit, !unit.isEmpty { return known(unit) }
        if column.normalizedName.contains("jd") || column.normalizedName == "barytime" { return 1 }
        return header.string("TIMEUNIT").map(known) ?? 1
    }
}

extension PreviewPage {
    /// Makes dates of the times, for the readout and for the ticks.
    static let datesScript = #"""
      function dateAxis(zero, unit) {
        var DAY = 86400, LIMIT = 5e10;
        function pad(n, width) { n = String(n); while (n.length < width) n = '0' + n; return n; }
        // Seconds are rounded to a multiple of the step
        function moment(seconds, step) {
          var rounded = Math.round(seconds / step) * step, whole = Math.floor(rounded + 1e-6), d = new Date(whole * 1000);
          return {year: d.getUTCFullYear(), month: d.getUTCMonth() + 1, day: d.getUTCDate(), hour: d.getUTCHours(), minute: d.getUTCMinutes(),
                  second: d.getUTCSeconds() + Math.max(0, rounded - whole), date: d.toISOString().slice(0, 10)};
        }
        function start(year, month, day) { return Date.UTC(year, month - 1, day || 1) / 1000; }
        return {
          // To a second
          text: function (time) {
            var seconds = zero + time * unit;
            if (!(Math.abs(seconds) < LIMIT)) return '';
            var m = moment(seconds, 1);
            return m.date + ' ' + pad(m.hour, 2) + ':' + pad(m.minute, 2) + ':' + pad(m.second, 2);
          },
          // At round dates or times of the day, with the day that these are of. Null if the range is too long or too narrow for them
          ticks: function (from, to, count) {
            var low = zero + from * unit, high = zero + to * unit, wanted = (high - low) / count * 0.999, found = [], step, y, m, i;
            if (!(Math.abs(low) < LIMIT && Math.abs(high) < LIMIT && wanted > 0)) return null;
            function fits(length) { return function (n) { return n * length >= wanted; }; }
            function add(seconds, label) { if (seconds >= low && seconds <= high) found.push({value: (seconds - zero) / unit, label: label}); }
            var first = moment(low, 1), last = moment(high, 1);
            if (wanted > 15 * DAY) {
              step = [1, 2, 3, 6].find(fits(30.5 * DAY));
              if (step) {
                for (y = first.year; y <= last.year; y++) for (m = 1; m <= 12; m += step) add(start(y, m), pad(y, 4) + '-' + pad(m, 2));
                return {ticks: found, day: null};
              }
              step = [1, 2, 5, 10, 20, 50, 100, 200, 500].find(fits(365.25 * DAY));
              if (!step) return null;
              for (y = Math.ceil(first.year / step) * step; y <= last.year; y += step) add(start(y, 1), pad(y, 4));
              return {ticks: found, day: null};
            }
            if (wanted > DAY / 2) {
              // From the first of each month, but not too close to that of the next one
              step = [1, 2, 5, 10, 15].find(fits(DAY)) || 15;
              for (i = first.year * 12 + first.month - 1; i <= last.year * 12 + last.month - 1; i++) {
                y = Math.floor(i / 12); m = i % 12 + 1;
                var length = Math.round((start(y, m + 1) - start(y, m)) / DAY);
                for (var d = 1; d <= length; d += step)
                  if (d === 1 || length + 1 - d >= Math.floor((step + 1) / 2)) add(start(y, m, d), pad(y, 4) + '-' + pad(m, 2) + '-' + pad(d, 2));
              }
              return {ticks: found, day: null};
            }
            var digits = 0;
            step = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200].find(fits(1)) || 43200;
            if (wanted < 0.5) {
              var power = Math.pow(10, Math.floor(Math.log10(wanted)));
              step = [1, 2, 5, 10].find(fits(power)) * power;
              digits = -Math.floor(Math.log10(step) + 1e-9);
            }
            // Julian dates are not more precise than that
            if (digits > 3) return null;
            for (i = Math.ceil(low / step); i <= Math.floor(high / step); i++) {
              var t = moment(i * step, step), label = pad(t.hour, 2) + ':' + pad(t.minute, 2);
              if (step < 60) label += ':' + pad(t.second.toFixed(digits), digits ? digits + 3 : 2);
              add(i * step, i * step % DAY === 0 ? t.date : label);
            }
            return {ticks: found, day: first.date === last.date ? first.date : first.date + ' – ' + last.date};
          }
        };
      }
    """#
}
