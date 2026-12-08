#pragma once

static constexpr int SURFACE_VERSION = 5;

// Each simplified triangle names the distinct raw faces underlying its input triangles. Store sorted IDs as deltas.
static inline std::string encode_provenance(const vector<vector<int>> &provenance) {
    std::string bytes;
    auto append = [&](uint32_t value) {
        while (value >= 128) {
            bytes.push_back((char)((value & 127) | 128));
            value >>= 7;
        }
        bytes.push_back((char)value);
    };
    for (const auto &faces : provenance) {
        append(faces.size());
        int previous = 0;
        for (int face : faces) {
            append(face - previous);
            previous = face;
        }
    }
    return bytes;
}

static inline vector<vector<int>> decode_provenance(const std::string &data, size_t at, size_t end, int triangles) {
    auto read = [&]() {
        uint32_t value = 0;
        for (unsigned shift = 0; at < end && shift < 31; shift += 7) {
            unsigned byte = (unsigned char)data[at++];
            if (shift == 28 && byte > 7) break;
            value |= (byte & 127) << shift;
            if (byte < 128) return value;
        }
        throw std::runtime_error("invalid surface provenance integer");
    };
    if (triangles < 0 || (size_t)triangles > end - at)
        throw std::runtime_error("invalid surface provenance triangle count");
    vector<vector<int>> provenance(triangles);
    for (auto &faces : provenance) {
        uint32_t count = read(), face = 0;
        if (count == 0 || count > end - at) throw std::runtime_error("invalid surface provenance face count");
        faces.reserve(count);
        for (uint32_t n = 0; n < count; n++) {
            uint32_t delta = read();
            if ((n && delta == 0) || delta > 0x7fffffff - face)
                throw std::runtime_error("invalid surface provenance face ID");
            face += delta;
            faces.push_back((int)face);
        }
    }
    if (at != end) throw std::runtime_error("trailing surface provenance bytes");
    return provenance;
}
