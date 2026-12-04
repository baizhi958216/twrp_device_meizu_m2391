// SPDX-License-Identifier: Apache-2.0
#include <libavb/libavb.h>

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
    int month = std::stoi(date.substr(5, 2));
    int day = std::stoi(date.substr(8, 2));
    return month >= 1 && month <= 12 && day >= 1 && day <= 31;
}

int main(int argc, char** argv) {
    Metadata root, system;
    if (argc != 3 || !root.read(argv[1]) || !system.read(argv[2]) ||
        !system_key_matches(root, system)) {
        fputs("Cannot validate slot vbmeta and vbmeta_system\n", stderr);
        return 1;
    }

    auto release = system.property("com.android.build.system.os_version");
    auto patch = system.property("com.android.build.system.security_patch");
    auto vendor_patch = root.property("com.android.build.vendor.security_patch");
    auto fingerprint = system.property("com.android.build.product.fingerprint");
    // The product fingerprint carries the device even on generic system builds.
    auto colon = fingerprint.find(':');
    auto slash = fingerprint.rfind('/', colon);
    if (colon == std::string::npos || slash == std::string::npos) return 1;
    auto device = fingerprint.substr(slash + 1, colon - slash - 1);
    const bool supported_release = release == "16" || release == "17" ||
                                   (release == "13" && device == "meizu20Pro");
    if (!supported_release || !is_patch_date(patch) ||
        !is_patch_date(vendor_patch) || (device != "meizu20Pro" && device != "m2391")) {
        fputs("Unsupported m2391 slot properties\n", stderr);
        return 1;
    }
    printf("%s %s %s %s\n", release.c_str(), patch.c_str(), vendor_patch.c_str(), device.c_str());
}
