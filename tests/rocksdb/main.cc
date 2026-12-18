#include <rocksdb/db.h>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>

static void check(const rocksdb::Status& status) {
    if (!status.ok()) {
        std::fprintf(stderr, "%s\n", status.ToString().c_str());
        std::exit(1);
    }
}

int main(int argc, char** argv) {
    if (argc != 2) return 2;
    rocksdb::Options options;
    options.compression = rocksdb::kZSTD;
    options.create_if_missing = true;
    options.error_if_exists = true;
    std::unique_ptr<rocksdb::DB> database;
    check(rocksdb::DB::Open(options, argv[1], &database));
    const std::string value(32768, 'x');
    check(database->Put({}, "key", value));
    check(database->Flush({}));
    check(database->Close());
    database.reset();
    options.create_if_missing = false;
    options.error_if_exists = false;
    check(rocksdb::DB::Open(options, argv[1], &database));
    std::string result;
    check(database->Get({}, "key", &result));
    check(database->Close());
    return result != value;
}
