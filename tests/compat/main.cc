import leaf;
extern "C" int printf(const char*, ...);
int main() {
  printf("object=%d bmi=%d macro=%d pthread=%d\n", compiled_size(), (int)sizeof(Token), mode, threads);
}
