// SPDX-License-Identifier: Apache-2.0
#include <libavb/libavb.h>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

struct Metadata {
    std::vector<uint8_t> bytes;
    const uint8_t* signing_key = nullptr;
    size_t key_size = 0;

    bool read(const char* path) {
        FILE* file = fopen(path, "rb");
        if (!file) {
            perror(path);
            return false;
        }
        // libavb's maximum vbmeta size. Partitions may have trailing padding.
        bytes.resize(64 * 1024);
        size_t size = fread(bytes.data(), 1, bytes.size(), file);
        bool ok = !ferror(file);
        fclose(file);
        bytes.resize(size);
        return ok && size >= sizeof(AvbVBMetaImageHeader) &&
               avb_vbmeta_image_verify(bytes.data(), size, &signing_key, &key_size) ==
                       AVB_VBMETA_VERIFY_RESULT_OK;
    }

    std::string property(const char* name) const {
        size_t size = 0;
        const char* value = avb_property_lookup(bytes.data(), bytes.size(), name, 0, &size);
        return value ? std::string(value, size) : "";
    }
};

// Check the two images agree on the system signing key. Reading these local
// descriptors identifies the installed ROM, independently of bootloader lock state.
static bool system_key_matches(const Metadata& root, const Metadata& system) {
    size_t count;
    auto descriptors = avb_descriptor_get_all(root.bytes.data(), root.bytes.size(), &count);
    if (!descriptors) return false;
    bool matches = false;
    for (size_t i = 0; i < count; ++i) {
        const auto* raw = descriptors[i];
        if (avb_be64toh(raw->tag) != AVB_DESCRIPTOR_TAG_CHAIN_PARTITION) continue;
        const auto* chain = reinterpret_cast<const AvbChainPartitionDescriptor*>(raw);
        AvbChainPartitionDescriptor desc;
        if (!avb_chain_partition_descriptor_validate_and_byteswap(chain, &desc)) break;
        const auto* name = reinterpret_cast<const uint8_t*>(chain + 1);
        if (desc.partition_name_len != strlen("vbmeta_system") ||
            memcmp(name, "vbmeta_system", desc.partition_name_len) != 0) continue;
        matches = desc.public_key_len == system.key_size &&
                  memcmp(name + desc.partition_name_len, system.signing_key, system.key_size) == 0;
        break;
    }
    avb_free(descriptors);
    return matches;
}

static bool is_patch_date(const std::string& date) {
    if (date.size() != 10 || date[4] != '-' || date[7] != '-') return false;
    for (size_t i = 0; i < date.size(); ++i) {
        if (i != 4 && i != 7 && (date[i] < '0' || date[i] > '9')) return false;
    }
    const int year = std::stoi(date.substr(0, 4));
    const int month = std::stoi(date.substr(5, 2));
    const int day = std::stoi(date.substr(8, 2));
    if (year == 0 || month < 1 || month > 12 || day < 1) return false;
    constexpr int days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return day <= days[month - 1] + (month == 2 && leap);
}

// The boot slot is mounted outside the recovery root. Never follow a ROM
// symlink back into recovery, import other files, or execute property values.
static bool read_build_prop(const char* root, bool system, std::string* contents) {
    constexpr int dir_flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW;
    int dir = open(root, dir_flags);
    if (dir < 0) return false;
    if (system) {
        int nested = openat(dir, "system", dir_flags);
        if (nested >= 0) {
            close(dir);
            dir = nested;
        } else if (errno != ENOENT) {
            close(dir);
            return false;
        }
    }
    constexpr int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK;
    int fd = openat(dir, "build.prop", flags);
    if (fd < 0 && errno == ENOENT) {
        int etc = openat(dir, "etc", dir_flags);
        if (etc >= 0) {
            fd = openat(etc, "build.prop", flags);
            close(etc);
        }
    }
    close(dir);
    if (fd < 0) return false;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 256 * 1024) {
        close(fd);
        return false;
    }
    contents->resize(st.st_size);
    size_t used = 0;
    while (used < contents->size()) {
        ssize_t n = read(fd, &(*contents)[used], contents->size() - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        used += n;
    }
    close(fd);
    return used == contents->size() && contents->find('\0') == std::string::npos;
}

// A second source may fill an absent value, never replace or contradict it.
static bool merge_property(const std::string& text, const std::string& key, std::string* value) {
    size_t pos = 0;
    while (pos < text.size()) {
        auto end = text.find('\n', pos);
        auto line = text.substr(pos, end - pos);
        pos = end == std::string::npos ? text.size() : end + 1;
        auto eq = line.find('=');
        if (eq == std::string::npos) continue;
        auto name = line.substr(0, eq);
        name.erase(0, name.find_first_not_of(" \t"));
        name.erase(name.find_last_not_of(" \t") + 1);
        if (name != key) continue;
        auto v = line.substr(eq + 1);
        v.erase(0, v.find_first_not_of(" \t"));
        v.erase(v.find_last_not_of(" \t\r") + 1);
        if (v.empty() || (!value->empty() && v != *value)) {
            fprintf(stderr, "Invalid or conflicting %s\n", key.c_str());
            return false;
        }
        *value = v;
    }
    return true;
}

static std::string fingerprint_device(const std::string& fingerprint) {
    auto colon = fingerprint.find(':');
    auto slash = fingerprint.rfind('/', colon);
    if (colon == std::string::npos || slash == std::string::npos) return "";
    return fingerprint.substr(slash + 1, colon - slash - 1);
}

int main(int argc, char** argv) {
    Metadata root, system;
    if ((argc != 3 && argc != 5) || !root.read(argv[1]) || !system.read(argv[2]) ||
        !system_key_matches(root, system)) {
        fputs("Cannot validate slot vbmeta and vbmeta_system\n", stderr);
        return 1;
    }

    auto release = system.property("com.android.build.system.os_version");
    auto patch = system.property("com.android.build.system.security_patch");
    auto vendor_patch = root.property("com.android.build.vendor.security_patch");
    auto fingerprint = system.property("com.android.build.product.fingerprint");
    auto vendor_boot = root.property("com.android.build.vendor_boot.fingerprint");
    if (fingerprint.empty()) fingerprint = vendor_boot;
    // The split Lineage base used by ColorOS shares its upper image. Only the
    // hardware-specific vendor and vendor_boot fingerprints can identify it.
    if (fingerprint.rfind("Meizu/lineage_meizu_qssi/meizu_qssi:", 0) == 0) {
        auto vendor = root.property("com.android.build.vendor.fingerprint");
        if (vendor.rfind("Meizu/vendor_m2391/m2391:", 0) != 0 ||
            vendor != vendor_boot) {
            fputs("Cannot confirm m2391 vendor identity for QSSI\n", stderr);
            return 1;
        }
        fingerprint = vendor;
    }
    auto device = fingerprint_device(fingerprint);
    // Stock and community builds can share the vbmeta_system signing key.
    // Older releases may have no vendor_boot fingerprint.
    auto hardware = fingerprint_device(vendor_boot);
    if ((hardware == "m2391" || hardware == "meizu20Pro") && hardware != device) {
        fputs("Inconsistent vendor_boot and product identities\n", stderr);
        return 1;
    }
    if (device != "meizu20Pro" && device != "m2391") {
        fputs("Unsupported m2391 slot identity\n", stderr);
        return 1;
    }

    if (release.empty() || patch.empty() || vendor_patch.empty()) {
        // Exit 2 only for a verified slot that needs logical partitions.
        if (argc == 3) return 2;
        std::string sys, ven;
        if (!read_build_prop(argv[3], true, &sys) || !read_build_prop(argv[4], false, &ven)) {
            fputs("Cannot read boot slot system/vendor build.prop\n", stderr);
            return 1;
        }
        if (!merge_property(sys, "ro.build.version.release", &release) ||
            !merge_property(sys, "ro.build.version.security_patch", &patch) ||
            !merge_property(ven, "ro.vendor.build.security_patch", &vendor_patch) ||
            !merge_property(ven, "ro.product.vendor.device", &device)) return 1;
    }
    // Accept numeric Android releases from the device's launch version onward.
    if (release.size() != 2 || release.find_first_not_of("0123456789") != std::string::npos ||
        release < "13" || !is_patch_date(patch) || !is_patch_date(vendor_patch)) {
        fputs("Incomplete or invalid m2391 slot properties\n", stderr);
        return 1;
    }
    printf("%s %s %s %s\n", release.c_str(), patch.c_str(), vendor_patch.c_str(), device.c_str());
}
