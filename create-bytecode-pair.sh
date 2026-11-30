echo 'hex"' > pair.bytecode
hnc -e cancun -b src/LPToken.huff >> pair.bytecode
echo '"' >> pair.bytecode
